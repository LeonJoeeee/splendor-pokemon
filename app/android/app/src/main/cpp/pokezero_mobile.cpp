// Zero-dependency C++17 ARM64 NEON inference + Fair Multi-World MaxN CRN-PUCT engine
// for Splendor: Pokémon (PokeZero-Uni PZ02, unified 2P/3P/4P).
//
// Reuses single-source-of-truth headers from train/cpp/{cards_data,engine,action_map,features}.hpp.
// Designed for Snapdragon 8 (arm64-v8a) via Android NDK + CMake, with portable scalar fallback
// for x86_64 host golden-vector verification against PyTorch FP16.

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <limits>
#include <memory>
#include <vector>

#if defined(__AVX2__) && defined(__FMA__)
#include <immintrin.h>
#define PZ_HAS_AVX2 1
#else
#define PZ_HAS_AVX2 0
#endif

#if defined(__ARM_NEON) || defined(__aarch64__)
#include <arm_neon.h>
#define PZ_HAS_NEON 1
#else
#define PZ_HAS_NEON 0
#endif

#include "action_map.hpp"
#include "cards_data.hpp"
#include "engine.hpp"
#include "features.hpp"

#define PZ_EXPORT __attribute__((visibility("default"))) __attribute__((used))

namespace pokezero_mobile {

using namespace pokezero;

constexpr float kInternalCPuct = 0.75f;
constexpr float kInternalFpuReduction = 0.15f;
constexpr float kRootFpuReduction = 0.10f;
constexpr int kMaxSeqLen = 1 + kNumCardSlots;  // 27 tokens (1 global + 26 card slots)

// ---------------- Fast IEEE 754 binary16 -> float32 ----------------
inline float fp16_to_fp32(uint16_t h) {
  uint32_t sign = static_cast<uint32_t>(h & 0x8000u) << 16;
  uint32_t exp = (h >> 10) & 0x1Fu;
  uint32_t mant = h & 0x03FFu;
  uint32_t bits = 0;

  if (exp == 0) {
    if (mant == 0) {
      bits = sign;
    } else {
      // Subnormal
      exp = 1;
      while ((mant & 0x0400u) == 0) {
        mant <<= 1;
        --exp;
      }
      mant &= 0x03FFu;
      bits = sign | ((exp + 127u - 15u) << 23) | (mant << 13);
    }
  } else if (exp == 31) {
    bits = sign | 0x7F800000u | (mant << 13);
  } else {
    bits = sign | ((exp + 127u - 15u) << 23) | (mant << 13);
  }

  float out = 0.0f;
  std::memcpy(&out, &bits, sizeof(float));
  return out;
}

// ---------------- NEON / Scalar Math Kernels ----------------
inline float dot_f32(const float* a, const float* b, int n) {
#if PZ_HAS_NEON
  float32x4_t acc0 = vdupq_n_f32(0.0f);
  float32x4_t acc1 = vdupq_n_f32(0.0f);
  int i = 0;
  for (; i + 8 <= n; i += 8) {
    acc0 = vfmaq_f32(acc0, vld1q_f32(a + i), vld1q_f32(b + i));
    acc1 = vfmaq_f32(acc1, vld1q_f32(a + i + 4), vld1q_f32(b + i + 4));
  }
  acc0 = vaddq_f32(acc0, acc1);
  for (; i + 4 <= n; i += 4) {
    acc0 = vfmaq_f32(acc0, vld1q_f32(a + i), vld1q_f32(b + i));
  }
  float sum = vaddvq_f32(acc0);
  for (; i < n; ++i) sum += a[i] * b[i];
  return sum;
#elif PZ_HAS_AVX2
  __m256 acc0 = _mm256_setzero_ps();
  __m256 acc1 = _mm256_setzero_ps();
  int i = 0;
  for (; i + 16 <= n; i += 16) {
    acc0 = _mm256_fmadd_ps(_mm256_loadu_ps(a + i), _mm256_loadu_ps(b + i), acc0);
    acc1 = _mm256_fmadd_ps(_mm256_loadu_ps(a + i + 8), _mm256_loadu_ps(b + i + 8), acc1);
  }
  acc0 = _mm256_add_ps(acc0, acc1);
  for (; i + 8 <= n; i += 8) {
    acc0 = _mm256_fmadd_ps(_mm256_loadu_ps(a + i), _mm256_loadu_ps(b + i), acc0);
  }
  __m128 hi = _mm256_extractf128_ps(acc0, 1);
  __m128 lo = _mm256_castps256_ps128(acc0);
  __m128 s = _mm_add_ps(lo, hi);
  s = _mm_hadd_ps(s, s);
  s = _mm_hadd_ps(s, s);
  float sum = _mm_cvtss_f32(s);
  for (; i < n; ++i) sum += a[i] * b[i];
  return sum;
#else
  float sum = 0.0f;
  for (int i = 0; i < n; ++i) sum += a[i] * b[i];
  return sum;
#endif
}

inline void linear_vec(const float* x, const float* w, const float* b,
                       float* out, int in_dim, int out_dim) {
  for (int o = 0; o < out_dim; ++o) {
    out[o] = b[o] + dot_f32(x, w + static_cast<size_t>(o) * in_dim, in_dim);
  }
}

// Weight-stationary 4-token-tiled linear projection across active tokens.
// Loads each weight row once for all n_valid tokens (~20x less weight bandwidth on v2).
inline void linear_batch_valid(const float* x_base, size_t x_stride,
                               const float* w, const float* b,
                               float* out_base, size_t out_stride,
                               const int* valid_indices, int n_valid,
                               int in_dim, int out_dim) {
  for (int o = 0; o < out_dim; ++o) {
    const float* wo = w + static_cast<size_t>(o) * in_dim;
    const float bo = b[o];
    int vi = 0;
#if PZ_HAS_NEON
    for (; vi + 3 < n_valid; vi += 4) {
      const float* x0 = x_base + static_cast<size_t>(valid_indices[vi + 0]) * x_stride;
      const float* x1 = x_base + static_cast<size_t>(valid_indices[vi + 1]) * x_stride;
      const float* x2 = x_base + static_cast<size_t>(valid_indices[vi + 2]) * x_stride;
      const float* x3 = x_base + static_cast<size_t>(valid_indices[vi + 3]) * x_stride;
      float32x4_t a0 = vdupq_n_f32(0.0f);
      float32x4_t a1 = vdupq_n_f32(0.0f);
      float32x4_t a2 = vdupq_n_f32(0.0f);
      float32x4_t a3 = vdupq_n_f32(0.0f);
      int k = 0;
      for (; k + 4 <= in_dim; k += 4) {
        float32x4_t wv = vld1q_f32(wo + k);
        a0 = vfmaq_f32(a0, vld1q_f32(x0 + k), wv);
        a1 = vfmaq_f32(a1, vld1q_f32(x1 + k), wv);
        a2 = vfmaq_f32(a2, vld1q_f32(x2 + k), wv);
        a3 = vfmaq_f32(a3, vld1q_f32(x3 + k), wv);
      }
      float s0 = bo + vaddvq_f32(a0);
      float s1 = bo + vaddvq_f32(a1);
      float s2 = bo + vaddvq_f32(a2);
      float s3 = bo + vaddvq_f32(a3);
      for (; k < in_dim; ++k) {
        float wk = wo[k];
        s0 += x0[k] * wk;
        s1 += x1[k] * wk;
        s2 += x2[k] * wk;
        s3 += x3[k] * wk;
      }
      out_base[static_cast<size_t>(valid_indices[vi + 0]) * out_stride + o] = s0;
      out_base[static_cast<size_t>(valid_indices[vi + 1]) * out_stride + o] = s1;
      out_base[static_cast<size_t>(valid_indices[vi + 2]) * out_stride + o] = s2;
      out_base[static_cast<size_t>(valid_indices[vi + 3]) * out_stride + o] = s3;
    }
#elif PZ_HAS_AVX2
    auto hsum = [](__m256 v) -> float {
      __m128 hi = _mm256_extractf128_ps(v, 1);
      __m128 lo = _mm256_castps256_ps128(v);
      __m128 s = _mm_add_ps(lo, hi);
      s = _mm_hadd_ps(s, s);
      s = _mm_hadd_ps(s, s);
      return _mm_cvtss_f32(s);
    };
    for (; vi + 3 < n_valid; vi += 4) {
      const float* x0 = x_base + static_cast<size_t>(valid_indices[vi + 0]) * x_stride;
      const float* x1 = x_base + static_cast<size_t>(valid_indices[vi + 1]) * x_stride;
      const float* x2 = x_base + static_cast<size_t>(valid_indices[vi + 2]) * x_stride;
      const float* x3 = x_base + static_cast<size_t>(valid_indices[vi + 3]) * x_stride;
      __m256 a0 = _mm256_setzero_ps();
      __m256 a1 = _mm256_setzero_ps();
      __m256 a2 = _mm256_setzero_ps();
      __m256 a3 = _mm256_setzero_ps();
      int k = 0;
      for (; k + 8 <= in_dim; k += 8) {
        __m256 wv = _mm256_loadu_ps(wo + k);
        a0 = _mm256_fmadd_ps(_mm256_loadu_ps(x0 + k), wv, a0);
        a1 = _mm256_fmadd_ps(_mm256_loadu_ps(x1 + k), wv, a1);
        a2 = _mm256_fmadd_ps(_mm256_loadu_ps(x2 + k), wv, a2);
        a3 = _mm256_fmadd_ps(_mm256_loadu_ps(x3 + k), wv, a3);
      }
      float s0 = bo + hsum(a0);
      float s1 = bo + hsum(a1);
      float s2 = bo + hsum(a2);
      float s3 = bo + hsum(a3);
      for (; k < in_dim; ++k) {
        float wk = wo[k];
        s0 += x0[k] * wk;
        s1 += x1[k] * wk;
        s2 += x2[k] * wk;
        s3 += x3[k] * wk;
      }
      out_base[static_cast<size_t>(valid_indices[vi + 0]) * out_stride + o] = s0;
      out_base[static_cast<size_t>(valid_indices[vi + 1]) * out_stride + o] = s1;
      out_base[static_cast<size_t>(valid_indices[vi + 2]) * out_stride + o] = s2;
      out_base[static_cast<size_t>(valid_indices[vi + 3]) * out_stride + o] = s3;
    }
#endif
    for (; vi < n_valid; ++vi) {
      int tok = valid_indices[vi];
      out_base[static_cast<size_t>(tok) * out_stride + o] =
          bo + dot_f32(x_base + static_cast<size_t>(tok) * x_stride, wo, in_dim);
    }
  }
}

inline float gelu_f32(float x) {
  // Exact PyTorch F.gelu(x, approximate='none')
  return 0.5f * x * (1.0f + std::erff(x * 0.7071067811865475244f));
}

inline void layer_norm(const float* x, const float* gamma, const float* beta,
                       float* out, int dim) {
  float mean = 0.0f;
  for (int i = 0; i < dim; ++i) mean += x[i];
  mean /= static_cast<float>(dim);

  float var = 0.0f;
  for (int i = 0; i < dim; ++i) {
    float d = x[i] - mean;
    var += d * d;
  }
  var /= static_cast<float>(dim);
  float inv_std = 1.0f / std::sqrt(var + 1e-5f);

  for (int i = 0; i < dim; ++i) {
    out[i] = (x[i] - mean) * inv_std * gamma[i] + beta[i];
  }
}

// ---------------- PZ02 Neural Network Weights & Forward ----------------
struct LayerWeights {
  std::vector<float> ln1_w, ln1_b;
  std::vector<float> qkv_w, qkv_b;
  std::vector<float> out_w, out_b;
  std::vector<float> ln2_w, ln2_b;
  std::vector<float> ff1_w, ff1_b;
  std::vector<float> ff2_w, ff2_b;
};

struct PZ02Model {
  int d_model = 0;
  int n_heads = 0;
  int head_dim = 0;
  int n_layers = 0;
  int d_ff = 0;

  // Input projections
  std::vector<float> g_proj_w, g_proj_b, g_ln_w, g_ln_b;
  std::vector<float> c_proj_w, c_proj_b, c_ln_w, c_ln_b;

  // Transformer layers
  std::vector<LayerWeights> layers;
  std::vector<float> final_ln_w, final_ln_b;

  // Policy heads
  std::vector<float> buy0_w, buy0_b, buy2_w, buy2_b;
  std::vector<float> res0_w, res0_b, res2_w, res2_b;
  std::vector<float> evo0_w, evo0_b, evo2_w, evo2_b;
  std::vector<float> ns0_w, ns0_b, ns2_w, ns2_b;

  // Value & aux heads (aux weights read to validate byte count; only win_head needed at inference)
  std::vector<float> vtrunk_w, vtrunk_b;
  std::vector<float> win_w, win_b;
  std::vector<float> sd_w, sd_b;
  std::vector<float> rt_w, rt_b;

  // Preallocated scratch workspace (zero per-eval heap allocations)
  struct Workspace {
    std::vector<float> x;        // [27, D]
    std::vector<float> norm_x;   // [27, D]
    std::vector<float> qkv;      // [27, 3*D]
    std::vector<float> attn_out; // [27, D]
    std::vector<float> ff_hid;   // [27, d_ff]
    std::vector<float> proj_tmp; // [D]
    std::vector<float> pooled;   // [3*D]
    std::vector<float> pair_buf; // [2*D]
    std::vector<float> head_hid; // [D]
    std::vector<float> v_hid;    // [D]

    void init(int d, int d_ff_) {
      x.resize(static_cast<size_t>(kMaxSeqLen) * d);
      norm_x.resize(static_cast<size_t>(kMaxSeqLen) * d);
      qkv.resize(static_cast<size_t>(kMaxSeqLen) * 3 * d);
      attn_out.resize(static_cast<size_t>(kMaxSeqLen) * d);
      ff_hid.resize(static_cast<size_t>(kMaxSeqLen) * d_ff_);
      proj_tmp.resize(static_cast<size_t>(d));
      pooled.resize(static_cast<size_t>(3 * d));
      pair_buf.resize(static_cast<size_t>(2 * d));
      head_hid.resize(static_cast<size_t>(d));
      v_hid.resize(static_cast<size_t>(d));
    }
  };
  mutable Workspace ws;

  bool load_from_bytes(const uint8_t* data, size_t len) {
    if (!data || len < 36) return false;
    if (std::memcmp(data, "PZ02", 4) != 0) return false;

    uint32_t hdr[8];
    std::memcpy(hdr, data + 4, sizeof(hdr));
    d_model = static_cast<int>(hdr[0]);
    n_heads = static_cast<int>(hdr[1]);
    n_layers = static_cast<int>(hdr[2]);
    d_ff = static_cast<int>(hdr[3]);
    int global_dim = static_cast<int>(hdr[4]);
    int card_slots = static_cast<int>(hdr[5]);
    int card_dim = static_cast<int>(hdr[6]);
    int num_tensors = static_cast<int>(hdr[7]);

    if (global_dim != kGlobalDim || card_slots != kNumCardSlots || card_dim != kCardFeatDim) {
      return false;
    }
    if (d_model <= 0 || d_model > 512 || n_heads <= 0 || (d_model % n_heads) != 0 ||
        (d_model % 2) != 0 || n_layers <= 0 || n_layers > 16 || d_ff <= 0 || d_ff > 2048) {
      return false;
    }
    if (num_tensors != 34 + 12 * n_layers) return false;
    head_dim = d_model / n_heads;

    size_t pos = 36;
    auto read_tensor = [&](std::vector<float>& dst, size_t count) -> bool {
      size_t nbytes = count * 2;
      if (pos + nbytes > len) return false;
      dst.resize(count);
      for (size_t i = 0; i < count; ++i) {
        uint16_t h = 0;
        std::memcpy(&h, data + pos + i * 2, sizeof(uint16_t));
        dst[i] = fp16_to_fp32(h);
      }
      pos += nbytes;
      return true;
    };

    const size_t D = static_cast<size_t>(d_model);
    const size_t D2 = D / 2;
    const size_t FF = static_cast<size_t>(d_ff);

    if (!read_tensor(g_proj_w, D * kGlobalDim)) return false;
    if (!read_tensor(g_proj_b, D)) return false;
    if (!read_tensor(g_ln_w, D)) return false;
    if (!read_tensor(g_ln_b, D)) return false;

    if (!read_tensor(c_proj_w, D * kCardFeatDim)) return false;
    if (!read_tensor(c_proj_b, D)) return false;
    if (!read_tensor(c_ln_w, D)) return false;
    if (!read_tensor(c_ln_b, D)) return false;

    layers.resize(static_cast<size_t>(n_layers));
    for (int l = 0; l < n_layers; ++l) {
      auto& lw = layers[l];
      if (!read_tensor(lw.ln1_w, D)) return false;
      if (!read_tensor(lw.ln1_b, D)) return false;
      if (!read_tensor(lw.qkv_w, 3 * D * D)) return false;
      if (!read_tensor(lw.qkv_b, 3 * D)) return false;
      if (!read_tensor(lw.out_w, D * D)) return false;
      if (!read_tensor(lw.out_b, D)) return false;
      if (!read_tensor(lw.ln2_w, D)) return false;
      if (!read_tensor(lw.ln2_b, D)) return false;
      if (!read_tensor(lw.ff1_w, FF * D)) return false;
      if (!read_tensor(lw.ff1_b, FF)) return false;
      if (!read_tensor(lw.ff2_w, D * FF)) return false;
      if (!read_tensor(lw.ff2_b, D)) return false;
    }

    if (!read_tensor(final_ln_w, D)) return false;
    if (!read_tensor(final_ln_b, D)) return false;

    if (!read_tensor(buy0_w, D2 * 2 * D)) return false;
    if (!read_tensor(buy0_b, D2)) return false;
    if (!read_tensor(buy2_w, D2)) return false;
    if (!read_tensor(buy2_b, 1)) return false;

    if (!read_tensor(res0_w, D2 * 2 * D)) return false;
    if (!read_tensor(res0_b, D2)) return false;
    if (!read_tensor(res2_w, D2)) return false;
    if (!read_tensor(res2_b, 1)) return false;

    if (!read_tensor(evo0_w, D2 * 2 * D)) return false;
    if (!read_tensor(evo0_b, D2)) return false;
    if (!read_tensor(evo2_w, D2)) return false;
    if (!read_tensor(evo2_b, 1)) return false;

    if (!read_tensor(ns0_w, D * 3 * D)) return false;
    if (!read_tensor(ns0_b, D)) return false;
    if (!read_tensor(ns2_w, 40 * D)) return false;
    if (!read_tensor(ns2_b, 40)) return false;

    if (!read_tensor(vtrunk_w, D * 3 * D)) return false;
    if (!read_tensor(vtrunk_b, D)) return false;

    if (!read_tensor(win_w, kMaxSeats * D)) return false;
    if (!read_tensor(win_b, kMaxSeats)) return false;

    if (!read_tensor(sd_w, kMaxSeats * D)) return false;
    if (!read_tensor(sd_b, kMaxSeats)) return false;

    if (!read_tensor(rt_w, D)) return false;
    if (!read_tensor(rt_b, 1)) return false;

    if (pos != len) return false;

    ws.init(d_model, d_ff);
    return true;
  }

  void forward(const float obs_global[kGlobalDim],
               const float obs_cards[kNumCardSlots * kCardFeatDim],
               const uint8_t legal_mask[kNumActions],
               float out_logits[kNumActions],
               float out_win_probs[kMaxSeats]) const {
    const int D = d_model;
    const int D2 = D / 2;
    const int H = n_heads;
    const int HD = head_dim;
    const float attn_scale = 1.0f / std::sqrt(static_cast<float>(HD));

    // Active tokens: token 0 is always global; tokens 1..26 are present cards.
    int valid_indices[kMaxSeqLen];
    int n_valid = 0;
    valid_indices[n_valid++] = 0;
    bool card_present[kNumCardSlots];
    for (int s = 0; s < kNumCardSlots; ++s) {
      bool pres = obs_cards[s * kCardFeatDim] > 0.5f;
      card_present[s] = pres;
      if (pres) valid_indices[n_valid++] = 1 + s;
    }

    // Token 0: global_proj (Linear -> LayerNorm -> GELU)
    linear_vec(obs_global, g_proj_w.data(), g_proj_b.data(), ws.proj_tmp.data(), kGlobalDim, D);
    layer_norm(ws.proj_tmp.data(), g_ln_w.data(), g_ln_b.data(), ws.x.data(), D);
    for (int i = 0; i < D; ++i) ws.x[i] = gelu_f32(ws.x[i]);

    // Tokens 1..26: card_proj for present slots only (absent slots stay zero & masked out)
    for (int s = 0; s < kNumCardSlots; ++s) {
      float* dst = ws.x.data() + static_cast<size_t>(1 + s) * D;
      if (!card_present[s]) {
        std::memset(dst, 0, sizeof(float) * D);
        continue;
      }
      linear_vec(obs_cards + static_cast<size_t>(s) * kCardFeatDim,
                 c_proj_w.data(), c_proj_b.data(), ws.proj_tmp.data(), kCardFeatDim, D);
      layer_norm(ws.proj_tmp.data(), c_ln_w.data(), c_ln_b.data(), dst, D);
      for (int i = 0; i < D; ++i) dst[i] = gelu_f32(dst[i]);
    }

    // Pre-LN Transformer blocks (iterating strictly over present tokens -> exact & faster!)
    float attn_scores[kMaxSeqLen];
    for (int l = 0; l < n_layers; ++l) {
      const auto& lw = layers[l];

      // LN1 + weight-stationary QKV for valid tokens
      for (int vi = 0; vi < n_valid; ++vi) {
        int tok = valid_indices[vi];
        layer_norm(ws.x.data() + static_cast<size_t>(tok) * D, lw.ln1_w.data(), lw.ln1_b.data(),
                   ws.norm_x.data() + static_cast<size_t>(tok) * D, D);
      }
      linear_batch_valid(ws.norm_x.data(), D, lw.qkv_w.data(), lw.qkv_b.data(),
                         ws.qkv.data(), 3 * D, valid_indices, n_valid, D, 3 * D);

      // Multi-head self-attention strictly over valid keys/values
      for (int vi = 0; vi < n_valid; ++vi) {
        int ti = valid_indices[vi];
        const float* q_all = ws.qkv.data() + static_cast<size_t>(ti) * 3 * D;
        float* aout = ws.attn_out.data() + static_cast<size_t>(ti) * D;

        for (int h = 0; h < H; ++h) {
          const float* qh = q_all + h * HD;
          float max_s = -std::numeric_limits<float>::infinity();
          for (int vj = 0; vj < n_valid; ++vj) {
            int tj = valid_indices[vj];
            const float* kh = ws.qkv.data() + static_cast<size_t>(tj) * 3 * D + D + h * HD;
            float sc = dot_f32(qh, kh, HD) * attn_scale;
            attn_scores[vj] = sc;
            if (sc > max_s) max_s = sc;
          }
          float sum_e = 0.0f;
          for (int vj = 0; vj < n_valid; ++vj) {
            float e = std::exp(attn_scores[vj] - max_s);
            attn_scores[vj] = e;
            sum_e += e;
          }
          float inv_e = 1.0f / sum_e;
          float* out_h = aout + h * HD;
          std::memset(out_h, 0, sizeof(float) * HD);
          for (int vj = 0; vj < n_valid; ++vj) {
            float w_att = attn_scores[vj] * inv_e;
            int tj = valid_indices[vj];
            const float* vh = ws.qkv.data() + static_cast<size_t>(tj) * 3 * D + 2 * D + h * HD;
            for (int k = 0; k < HD; ++k) {
              out_h[k] += w_att * vh[k];
            }
          }
        }
      }

      // Weight-stationary Out projection + Residual 1 + LN2
      linear_batch_valid(ws.attn_out.data(), D, lw.out_w.data(), lw.out_b.data(),
                         ws.norm_x.data(), D, valid_indices, n_valid, D, D);
      for (int vi = 0; vi < n_valid; ++vi) {
        int tok = valid_indices[vi];
        float* x_tok = ws.x.data() + static_cast<size_t>(tok) * D;
        const float* o_tok = ws.norm_x.data() + static_cast<size_t>(tok) * D;
        for (int i = 0; i < D; ++i) x_tok[i] += o_tok[i];
        layer_norm(x_tok, lw.ln2_w.data(), lw.ln2_b.data(),
                   ws.norm_x.data() + static_cast<size_t>(tok) * D, D);
      }
      // Weight-stationary FFN1 -> GELU -> FFN2 + Residual 2
      linear_batch_valid(ws.norm_x.data(), D, lw.ff1_w.data(), lw.ff1_b.data(),
                         ws.ff_hid.data(), d_ff, valid_indices, n_valid, D, d_ff);
      for (int vi = 0; vi < n_valid; ++vi) {
        float* fh = ws.ff_hid.data() + static_cast<size_t>(valid_indices[vi]) * d_ff;
        for (int i = 0; i < d_ff; ++i) fh[i] = gelu_f32(fh[i]);
      }
      linear_batch_valid(ws.ff_hid.data(), d_ff, lw.ff2_w.data(), lw.ff2_b.data(),
                         ws.norm_x.data(), D, valid_indices, n_valid, d_ff, D);
      for (int vi = 0; vi < n_valid; ++vi) {
        int tok = valid_indices[vi];
        float* x_tok = ws.x.data() + static_cast<size_t>(tok) * D;
        const float* f2_tok = ws.norm_x.data() + static_cast<size_t>(tok) * D;
        for (int i = 0; i < D; ++i) x_tok[i] += f2_tok[i];
      }
    }

    // Final LayerNorm for valid tokens
    for (int vi = 0; vi < n_valid; ++vi) {
      int tok = valid_indices[vi];
      const float* x_tok = ws.x.data() + static_cast<size_t>(tok) * D;
      float* out_tok = ws.norm_x.data() + static_cast<size_t>(tok) * D;
      layer_norm(x_tok, final_ln_w.data(), final_ln_b.data(), out_tok, D);
    }

    const float* h_g = ws.norm_x.data();  // [D]

    // Pooled [h_g, h_mean, h_max] -> [3*D]
    std::memcpy(ws.pooled.data(), h_g, sizeof(float) * D);
    float* h_mean = ws.pooled.data() + D;
    float* h_max = ws.pooled.data() + 2 * D;
    std::memset(h_mean, 0, sizeof(float) * D);
    int n_cards = n_valid - 1;
    if (n_cards > 0) {
      for (int i = 0; i < D; ++i) h_max[i] = -1e4f;
      for (int vi = 1; vi < n_valid; ++vi) {
        const float* hc = ws.norm_x.data() + static_cast<size_t>(valid_indices[vi]) * D;
        for (int i = 0; i < D; ++i) {
          h_mean[i] += hc[i];
          if (hc[i] > h_max[i]) h_max[i] = hc[i];
        }
      }
      float inv_c = 1.0f / static_cast<float>(n_cards);
      for (int i = 0; i < D; ++i) h_mean[i] *= inv_c;
    } else {
      std::memset(h_max, 0, sizeof(float) * D);
    }

    // Helper for 2-layer slot head: Linear(2D -> D/2) + GELU + Linear(D/2 -> 1)
    auto eval_slot_head = [&](int card_slot,
                              const std::vector<float>& w0, const std::vector<float>& b0,
                              const std::vector<float>& w2, const std::vector<float>& b2) -> float {
      const float* hc = ws.norm_x.data() + static_cast<size_t>(1 + card_slot) * D;
      std::memcpy(ws.pair_buf.data(), hc, sizeof(float) * D);
      std::memcpy(ws.pair_buf.data() + D, h_g, sizeof(float) * D);
      linear_vec(ws.pair_buf.data(), w0.data(), b0.data(), ws.head_hid.data(), 2 * D, D2);
      for (int i = 0; i < D2; ++i) ws.head_hid[i] = gelu_f32(ws.head_hid[i]);
      return b2[0] + dot_f32(ws.head_hid.data(), w2.data(), D2);
    };

    // Initialize all logits to -1e9f and compute strictly legal actions!
    for (int a = 0; a < kNumActions; ++a) out_logits[a] = -1e9f;

    // 0..16: Buy board (0..13) + Buy reserved (14..16)
    for (int s = 0; s < 17; ++s) {
      if (!legal_mask || legal_mask[s]) {
        if (card_present[s]) {
          out_logits[s] = eval_slot_head(s, buy0_w, buy0_b, buy2_w, buy2_b);
        }
      }
    }
    // 17..28: Reserve board (cards 0..11)
    for (int s = 0; s < 12; ++s) {
      if (!legal_mask || legal_mask[17 + s]) {
        if (card_present[s]) {
          out_logits[17 + s] = eval_slot_head(s, res0_w, res0_b, res2_w, res2_b);
        }
      }
    }
    // 68..75: Evolve board (cards 4..11); 76..78: Evolve reserved (cards 14..16)
    for (int k = 0; k < 8; ++k) {
      int a = 68 + k;
      if (!legal_mask || legal_mask[a]) {
        if (card_present[4 + k]) {
          out_logits[a] = eval_slot_head(4 + k, evo0_w, evo0_b, evo2_w, evo2_b);
        }
      }
    }
    for (int k = 0; k < 3; ++k) {
      int a = 76 + k;
      if (!legal_mask || legal_mask[a]) {
        if (card_present[14 + k]) {
          out_logits[a] = eval_slot_head(14 + k, evo0_w, evo0_b, evo2_w, evo2_b);
        }
      }
    }

    // 29..67 + 79: Non-slot head (40 logits)
    bool need_ns = (legal_mask == nullptr) || (legal_mask[79] != 0);
    if (!need_ns) {
      for (int a = 29; a < 68; ++a) {
        if (legal_mask[a]) {
          need_ns = true;
          break;
        }
      }
    }
    if (need_ns) {
      linear_vec(ws.pooled.data(), ns0_w.data(), ns0_b.data(), ws.head_hid.data(), 3 * D, D);
      for (int i = 0; i < D; ++i) ws.head_hid[i] = gelu_f32(ws.head_hid[i]);
      float ns_out[40];
      linear_vec(ws.head_hid.data(), ns2_w.data(), ns2_b.data(), ns_out, D, 40);
      for (int k = 0; k < 39; ++k) {
        if (!legal_mask || legal_mask[29 + k]) out_logits[29 + k] = ns_out[k];
      }
      if (!legal_mask || legal_mask[79]) out_logits[79] = ns_out[39];
    }

    // MaxN Value Head: active-seat-masked softmax over 4 relative seats
    linear_vec(ws.pooled.data(), vtrunk_w.data(), vtrunk_b.data(), ws.v_hid.data(), 3 * D, D);
    for (int i = 0; i < D; ++i) ws.v_hid[i] = gelu_f32(ws.v_hid[i]);
    float raw_win[kMaxSeats];
    linear_vec(ws.v_hid.data(), win_w.data(), win_b.data(), raw_win, D, kMaxSeats);

    constexpr int kSeatActiveIdx[kMaxSeats] = {79, 103, 127, 151};
    bool seat_active[kMaxSeats];
    float max_w = -std::numeric_limits<float>::infinity();
    for (int r = 0; r < kMaxSeats; ++r) {
      seat_active[r] = obs_global[kSeatActiveIdx[r]] > 0.5f;
      if (seat_active[r] && raw_win[r] > max_w) max_w = raw_win[r];
    }
    float sum_w = 0.0f;
    for (int r = 0; r < kMaxSeats; ++r) {
      if (seat_active[r]) {
        out_win_probs[r] = std::exp(raw_win[r] - max_w);
        sum_w += out_win_probs[r];
      } else {
        out_win_probs[r] = 0.0f;
      }
    }
    float inv_w = (sum_w > 0.0f) ? (1.0f / sum_w) : 0.0f;
    for (int r = 0; r < kMaxSeats; ++r) out_win_probs[r] *= inv_w;
  }
};

// ---------------- Fair Public State Wire Struct (Zero Hidden Info) ----------------
struct PZPublicState {
  int32_t num_players;
  int32_t current_player;
  int32_t turn_number;
  int32_t round_start_index;
  int32_t last_progress_turn;
  int32_t end_triggered_by;      // -1 or 0..N-1
  int32_t awaiting_discard;      // 0 or 1
  int32_t awaiting_evolve;       // 0 or 1
  int32_t evolve_from_reserved;  // 0 or 1
  int32_t token_pool[6];
  int32_t face_up[14];           // -1 or 0..89
  int32_t draw_pile_counts[5];   // public remaining counts ONLY
  int32_t tokens[4][6];
  int32_t purchased_len[4];
  int32_t purchased[4][90];
  int32_t evolved_len[4];
  int32_t evolved[4][90];
  int32_t reserved_len[4];
  int32_t reserved[4][3];            // -1 for opponents' blind reserves!
  int32_t reserved_is_blind[4][3];   // 0 or 1
  int32_t reserved_blind_pile[4][3]; // 0..2 (tier1/tier2/tier3)
};

inline bool reconstruct_determinized_state(const PZPublicState& pub, uint32_t det_seed, GameState& out_gs) {
  if (pub.num_players < 2 || pub.num_players > 4) return false;
  if (pub.current_player < 0 || pub.current_player >= pub.num_players) return false;

  GameState gs{};
  gs.num_players = static_cast<uint8_t>(pub.num_players);
  gs.current_player = static_cast<uint8_t>(pub.current_player);
  gs.turn_number = static_cast<uint16_t>(std::max(1, pub.turn_number));
  gs.round_start_index = static_cast<uint8_t>(std::clamp(pub.round_start_index, 0, pub.num_players - 1));
  gs.last_progress_turn = static_cast<uint16_t>(std::max(1, pub.last_progress_turn));
  gs.end_triggered_by = static_cast<int8_t>(pub.end_triggered_by);
  gs.awaiting_discard = pub.awaiting_discard != 0;
  gs.awaiting_evolve = pub.awaiting_evolve != 0;
  gs.evolve_from_reserved = pub.evolve_from_reserved != 0;
  gs.is_game_over = false;
  gs.winner_idx = -1;
  gs.rng_seed = det_seed;

  for (int t = 0; t < 6; ++t) gs.token_pool[t] = static_cast<int8_t>(pub.token_pool[t]);

  bool seen[kNumCards];
  std::memset(seen, 0, sizeof(seen));

  // Face-up board slots
  for (int bslot = 0; bslot < 14; ++bslot) {
    int cid = pub.face_up[bslot];
    int p = kBoardSlotPile[bslot];
    int idx = kBoardSlotIdx[bslot];
    if (cid >= 0 && cid < kNumCards) {
      gs.decks[p].face_up[idx] = static_cast<int8_t>(cid);
      seen[cid] = true;
    } else {
      gs.decks[p].face_up[idx] = -1;
    }
  }

  // Players' public + acting-player own state
  for (int p = 0; p < pub.num_players; ++p) {
    PlayerState& pl = gs.players[p];
    for (int t = 0; t < 6; ++t) pl.tokens[t] = static_cast<int8_t>(pub.tokens[p][t]);

    int plen = std::clamp(pub.purchased_len[p], 0, kMaxPurchased);
    pl.purchased_len = static_cast<uint8_t>(plen);
    for (int i = 0; i < plen; ++i) {
      int cid = pub.purchased[p][i];
      if (cid < 0 || cid >= kNumCards) return false;
      pl.purchased[i] = static_cast<int8_t>(cid);
      seen[cid] = true;
    }

    int elen = std::clamp(pub.evolved_len[p], 0, kMaxEvolved);
    pl.evolved_len = static_cast<uint8_t>(elen);
    for (int i = 0; i < elen; ++i) {
      int cid = pub.evolved[p][i];
      if (cid < 0 || cid >= kNumCards) return false;
      pl.evolved[i] = static_cast<int8_t>(cid);
      seen[cid] = true;
    }

    int rlen = std::clamp(pub.reserved_len[p], 0, kMaxReserved);
    pl.reserved_len = static_cast<uint8_t>(rlen);
    pl.blind_mask = 0;
    for (int j = 0; j < rlen; ++j) {
      bool is_blind = pub.reserved_is_blind[p][j] != 0;
      if (is_blind) pl.blind_mask |= static_cast<uint8_t>(1u << j);
      if (p == pub.current_player || !is_blind) {
        int cid = pub.reserved[p][j];
        if (cid < 0 || cid >= kNumCards) return false;
        pl.reserved[j] = static_cast<int8_t>(cid);
        seen[cid] = true;
      } else {
        pl.reserved[j] = -1;  // To be determinized below from unseen[pile]
      }
    }
    pl.refresh_derived();
  }

  // Collect exact unseen cards per pile and determinize with Mulberry32
  std::array<std::vector<int8_t>, kNumPiles> unseen;
  for (int c = 0; c < kNumCards; ++c) {
    if (!seen[c]) unseen[kCards[c].pile].push_back(static_cast<int8_t>(c));
  }
  Mulberry32 rng(det_seed);
  int cursor[kNumPiles] = {0, 0, 0, 0, 0};
  for (int pile = 0; pile < kNumPiles; ++pile) {
    if (!unseen[pile].empty()) {
      rng.shuffle_in_place(unseen[pile].data(), static_cast<int>(unseen[pile].size()));
    }
  }

  // Deal opponent blind reserves from their exact public pile
  for (int p = 0; p < pub.num_players; ++p) {
    if (p == pub.current_player) continue;
    PlayerState& pl = gs.players[p];
    for (uint8_t j = 0; j < pl.reserved_len; ++j) {
      if (!pl.is_blind_reserved_slot(j)) continue;
      int bpile = std::clamp(pub.reserved_blind_pile[p][j], 0, 2);
      if (cursor[bpile] >= static_cast<int>(unseen[bpile].size())) return false;
      pl.reserved[j] = unseen[bpile][cursor[bpile]++];
    }
  }

  // Deal remaining unseen cards into draw_piles (respecting public draw_pile_counts)
  for (int pile = 0; pile < kNumPiles; ++pile) {
    DeckState& dk = gs.decks[pile];
    dk.draw_head = 0;
    int avail = static_cast<int>(unseen[pile].size()) - cursor[pile];
    int want = std::clamp(pub.draw_pile_counts[pile], 0, std::min(avail, kMaxDrawPile));
    dk.draw_tail = static_cast<uint8_t>(want);
    for (int i = 0; i < want; ++i) {
      dk.draw_pile[i] = unseen[pile][cursor[pile] + i];
    }
  }

  out_gs = gs;
  return true;
}

// ---------------- Multi-World MaxN CRN-PUCT Search (Eval Mode) ----------------
struct SplitMix64 {
  uint64_t x;
  explicit SplitMix64(uint64_t seed) : x(seed ? seed : 0x9E3779B97F4A7C15ULL) {}
  uint64_t next_u64() {
    uint64_t z = (x += 0x9E3779B97F4A7C15ULL);
    z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9ULL;
    z = (z ^ (z >> 27)) * 0x94D049BB133111EBULL;
    return z ^ (z >> 31);
  }
  uint32_t next_u32() { return static_cast<uint32_t>(next_u64() >> 32); }
};

inline void terminal_win_shares(const GameState& st, float out_abs[kMaxSeats]) {
  for (int p = 0; p < kMaxSeats; ++p) out_abs[p] = 0.0f;
  int ws[kMaxPlayers];
  int nw = game_winners(st, ws);
  if (nw <= 0) return;
  float share = 1.0f / static_cast<float>(nw);
  for (int i = 0; i < nw; ++i) {
    if (ws[i] >= 0 && ws[i] < kMaxSeats) out_abs[ws[i]] = share;
  }
}

inline void rotate_rel_to_abs(const float rel[kMaxSeats], int viewer, int num_players,
                              float out_abs[kMaxSeats]) {
  for (int p = 0; p < kMaxSeats; ++p) out_abs[p] = 0.0f;
  for (int r = 0; r < num_players; ++r) {
    out_abs[(viewer + r) % num_players] = rel[r];
  }
}

inline void masked_softmax(const float raw_logits[kNumActions],
                           const uint8_t mask[kNumActions],
                           float out_probs[kNumActions]) {
  float max_l = -std::numeric_limits<float>::infinity();
  for (int a = 0; a < kNumActions; ++a) {
    if (mask[a] && raw_logits[a] > max_l) max_l = raw_logits[a];
  }
  double sum_e = 0.0;
  for (int a = 0; a < kNumActions; ++a) {
    if (mask[a]) {
      double e = std::exp(static_cast<double>(raw_logits[a] - max_l));
      out_probs[a] = static_cast<float>(e);
      sum_e += e;
    } else {
      out_probs[a] = 0.0f;
    }
  }
  float inv = (sum_e > 0.0) ? static_cast<float>(1.0 / sum_e) : 0.0f;
  for (int a = 0; a < kNumActions; ++a) out_probs[a] *= inv;
}

struct TreeEdge {
  uint8_t action = 0;
  float prior = 0.0f;
  int32_t visits = 0;
  float win_sum[kMaxSeats] = {0.0f, 0.0f, 0.0f, 0.0f};
  int32_t child_node = -1;
};

struct TreeNode {
  RLState state;
  int8_t player = 0;
  bool expanded = false;
  bool is_terminal = false;
  float terminal_val_abs[kMaxSeats] = {0.0f, 0.0f, 0.0f, 0.0f};
  float node_v_abs[kMaxSeats] = {0.0f, 0.0f, 0.0f, 0.0f};
  int32_t first_child = -1;
  uint8_t num_children = 0;
  int32_t total_visits = 0;
};

struct WorldTree {
  std::vector<TreeNode> nodes;
  std::vector<TreeEdge> edges;
  std::array<int32_t, kNumActions> root_edge_map;

  void reset(const RLState& root_state) {
    nodes.clear();
    edges.clear();
    nodes.reserve(128);
    edges.reserve(1024);
    root_edge_map.fill(-1);
    TreeNode root{};
    root.state = root_state;
    root.player = root_state.gs.current_player;
    root.is_terminal = root_state.gs.is_game_over;
    if (root.is_terminal) terminal_win_shares(root_state.gs, root.terminal_val_abs);
    nodes.push_back(root);
  }
};

struct PathStep {
  int32_t node_idx;
  int32_t edge_idx;
};

int run_mobile_search(const PZ02Model& model,
                      const std::vector<RLState>& world_states,
                      int num_sims,
                      float out_root_win_probs_rel[kMaxSeats]) {
  const int D = static_cast<int>(world_states.size());
  const RLState& rs0 = world_states[0];
  const int num_players = rs0.gs.num_players;
  const int root_viewer = rs0.gs.current_player;

  uint8_t root_mask[kNumActions];
  int num_legal = legal_rl_mask(rs0, root_mask);
  if (num_legal == 0) {
    if (out_root_win_probs_rel) {
      for (int r = 0; r < kMaxSeats; ++r) out_root_win_probs_rel[r] = 0.0f;
    }
    return -1;
  }

  float obs_g[kGlobalDim];
  float obs_c[kNumCardSlots * kCardFeatDim];
  float raw_logits[kNumActions];
  float root_win_rel[kMaxSeats];

  encode_obs(rs0, root_viewer, obs_g, obs_c);
  model.forward(obs_g, obs_c, root_mask, raw_logits, root_win_rel);
  if (out_root_win_probs_rel) {
    std::memcpy(out_root_win_probs_rel, root_win_rel, sizeof(root_win_rel));
  }

  if (num_legal == 1) {
    for (int a = 0; a < kNumActions; ++a) {
      if (root_mask[a]) return a;
    }
  }

  float root_priors[kNumActions];
  masked_softmax(raw_logits, root_mask, root_priors);

  if (num_sims <= 0) {
    int best_a = -1;
    float best_l = -std::numeric_limits<float>::infinity();
    for (int a = 0; a < kNumActions; ++a) {
      if (root_mask[a] && raw_logits[a] > best_l) {
        best_l = raw_logits[a];
        best_a = a;
      }
    }
    return best_a;
  }

  float root_v_abs[kMaxSeats];
  rotate_rel_to_abs(root_win_rel, root_viewer, num_players, root_v_abs);

  std::vector<WorldTree> worlds(D);
  auto expand_node = [&](WorldTree& wt, int32_t node_idx, const uint8_t mask[kNumActions],
                         const float probs[kNumActions], const float v_abs[kMaxSeats], bool is_root) {
    TreeNode& n = wt.nodes[node_idx];
    n.expanded = true;
    std::memcpy(n.node_v_abs, v_abs, sizeof(n.node_v_abs));
    n.first_child = static_cast<int32_t>(wt.edges.size());
    uint8_t cnt = 0;
    for (int a = 0; a < kNumActions; ++a) {
      if (!mask[a]) continue;
      TreeEdge e{};
      e.action = static_cast<uint8_t>(a);
      e.prior = probs[a];
      int32_t eidx = static_cast<int32_t>(wt.edges.size());
      wt.edges.push_back(e);
      if (is_root) wt.root_edge_map[a] = eidx;
      ++cnt;
    }
    n.num_children = cnt;
  };

  for (int w = 0; w < D; ++w) {
    worlds[w].reset(world_states[w]);
    expand_node(worlds[w], 0, root_mask, root_priors, root_v_abs, true);
  }

  auto backup_path = [&](WorldTree& wt, const std::vector<PathStep>& path,
                         const float val_abs[kMaxSeats]) {
    for (int i = static_cast<int>(path.size()) - 1; i >= 0; --i) {
      TreeNode& parent = wt.nodes[path[i].node_idx];
      TreeEdge& edge = wt.edges[path[i].edge_idx];
      edge.visits += 1;
      for (int p = 0; p < num_players; ++p) edge.win_sum[p] += val_abs[p];
      parent.total_visits += 1;
    }
  };

  // Scale PUCT exploration & FPU reduction by 2 / N to match N-player win-share Q spread
  // (exact 1:1 parity with train/cpp/mcts_lib.cpp: 1.0x for 2P, 0.667x for 3P, 0.50x for 4P).
  const float np_scale = 2.0f / static_cast<float>(num_players);
  const float eff_c_puct = kInternalCPuct * np_scale;
  const float eff_int_fpu = kInternalFpuReduction * np_scale;
  const float eff_root_fpu = kRootFpuReduction * np_scale;

  auto select_internal_child = [&](const WorldTree& wt, int32_t node_idx) -> int32_t {
    const TreeNode& n = wt.nodes[node_idx];
    int p_idx = n.player;
    float sqrt_tot = std::sqrt(static_cast<float>(std::max(1, n.total_visits)));
    float visited_prior = 0.0f;
    for (int i = 0; i < n.num_children; ++i) {
      const TreeEdge& e = wt.edges[n.first_child + i];
      if (e.visits > 0) visited_prior += e.prior;
    }
    float fpu = n.node_v_abs[p_idx] - eff_int_fpu * std::sqrt(visited_prior);
    float best_sc = -std::numeric_limits<float>::infinity();
    int32_t best_e = n.first_child;
    for (int i = 0; i < n.num_children; ++i) {
      int32_t eidx = n.first_child + i;
      const TreeEdge& e = wt.edges[eidx];
      float q = (e.visits > 0) ? (e.win_sum[p_idx] / static_cast<float>(e.visits)) : fpu;
      float u = eff_c_puct * e.prior * sqrt_tot / (1.0f + static_cast<float>(e.visits));
      float sc = q + u;
      if (sc > best_sc) {
        best_sc = sc;
        best_e = eidx;
      }
    }
    return best_e;
  };

  std::vector<PathStep> path;
  path.reserve(64);
  uint8_t leaf_mask[kNumActions];
  float leaf_logits[kNumActions];
  float leaf_probs[kNumActions];
  float leaf_win_rel[kMaxSeats];
  float leaf_v_abs[kMaxSeats];

  for (int sim = 0; sim < num_sims; ++sim) {
    // Root-Pooled CRN PUCT selection (matching mcts_lib.cpp eval mode)
    float sqrt_tot = std::sqrt(static_cast<float>(std::max(1, sim)));
    int32_t vis[kNumActions] = {};
    float q_val[kNumActions] = {};
    float visited_prior = 0.0f;
    for (int a = 0; a < kNumActions; ++a) {
      if (!root_mask[a]) continue;
      int32_t na = 0;
      float wa = 0.0f;
      for (int wi = 0; wi < D; ++wi) {
        int32_t eidx = worlds[wi].root_edge_map[a];
        if (eidx >= 0) {
          na += worlds[wi].edges[eidx].visits;
          wa += worlds[wi].edges[eidx].win_sum[root_viewer];
        }
      }
      vis[a] = na;
      if (na > 0) {
        q_val[a] = wa / static_cast<float>(na);
        visited_prior += root_priors[a];
      }
    }
    float fpu_root = root_v_abs[root_viewer] - eff_root_fpu * std::sqrt(visited_prior);
    float best_sc = -std::numeric_limits<float>::infinity();
    int root_act = -1;
    for (int a = 0; a < kNumActions; ++a) {
      if (!root_mask[a]) continue;
      float q = (vis[a] > 0) ? q_val[a] : fpu_root;
      float u = eff_c_puct * root_priors[a] * sqrt_tot / (1.0f + static_cast<float>(vis[a]));
      float sc = q + u;
      if (sc > best_sc) {
        best_sc = sc;
        root_act = a;
      }
    }
    int w = vis[root_act] % D;
    WorldTree& wt = worlds[w];
    path.clear();

    int32_t root_eidx = wt.root_edge_map[root_act];
    path.push_back({0, root_eidx});
    int32_t cur_node = wt.edges[root_eidx].child_node;
    if (cur_node < 0) {
      RLState next_rs = apply_rl_action(wt.nodes[0].state, root_act);
      TreeNode child{};
      child.state = next_rs;
      child.player = next_rs.gs.current_player;
      child.is_terminal = next_rs.gs.is_game_over;
      if (child.is_terminal) terminal_win_shares(next_rs.gs, child.terminal_val_abs);
      cur_node = static_cast<int32_t>(wt.nodes.size());
      wt.nodes.push_back(child);
      wt.edges[root_eidx].child_node = cur_node;
    }

    int depth = 1;
    bool backed_up = false;
    while (!wt.nodes[cur_node].is_terminal && wt.nodes[cur_node].expanded && depth < 64) {
      const TreeNode& n = wt.nodes[cur_node];
      if (n.num_children == 0) {
        RLState passed = n.state;
        apply_rl_pass_in_place(passed);
        float tv[kMaxSeats];
        if (passed.gs.is_game_over) {
          terminal_win_shares(passed.gs, tv);
        } else {
          std::memcpy(tv, n.node_v_abs, sizeof(tv));
        }
        backup_path(wt, path, tv);
        backed_up = true;
        break;
      }
      int32_t eidx = select_internal_child(wt, cur_node);
      path.push_back({cur_node, eidx});
      int32_t next_node = wt.edges[eidx].child_node;
      if (next_node < 0) {
        RLState next_rs = apply_rl_action(wt.nodes[cur_node].state, wt.edges[eidx].action);
        TreeNode child{};
        child.state = next_rs;
        child.player = next_rs.gs.current_player;
        child.is_terminal = next_rs.gs.is_game_over;
        if (child.is_terminal) terminal_win_shares(next_rs.gs, child.terminal_val_abs);
        next_node = static_cast<int32_t>(wt.nodes.size());
        wt.nodes.push_back(child);
        wt.edges[eidx].child_node = next_node;
      }
      cur_node = next_node;
      ++depth;
    }

    if (backed_up) continue;

    TreeNode& leaf = wt.nodes[cur_node];
    if (leaf.is_terminal) {
      backup_path(wt, path, leaf.terminal_val_abs);
      continue;
    }

    int nl = legal_rl_mask(leaf.state, leaf_mask);
    if (nl == 0) {
      RLState passed = leaf.state;
      apply_rl_pass_in_place(passed);
      float tv[kMaxSeats];
      if (passed.gs.is_game_over) {
        terminal_win_shares(passed.gs, tv);
      } else {
        encode_obs(leaf.state, leaf.player, obs_g, obs_c);
        model.forward(obs_g, obs_c, leaf_mask, leaf_logits, leaf_win_rel);
        rotate_rel_to_abs(leaf_win_rel, leaf.player, num_players, tv);
      }
      leaf.expanded = true;
      leaf.num_children = 0;
      std::memcpy(leaf.node_v_abs, tv, sizeof(tv));
      backup_path(wt, path, tv);
      continue;
    }

    encode_obs(leaf.state, leaf.player, obs_g, obs_c);
    model.forward(obs_g, obs_c, leaf_mask, leaf_logits, leaf_win_rel);
    masked_softmax(leaf_logits, leaf_mask, leaf_probs);
    rotate_rel_to_abs(leaf_win_rel, leaf.player, num_players, leaf_v_abs);
    expand_node(wt, cur_node, leaf_mask, leaf_probs, leaf_v_abs, false);
    backup_path(wt, path, leaf_v_abs);
  }

  // Finalize: choose most-visited root action across all worlds (tie-break by pooled Q, then prior)
  int best_a = -1;
  int32_t best_n = -1;
  float best_q = -1e9f;
  float best_p = -1e9f;
  for (int a = 0; a < kNumActions; ++a) {
    if (!root_mask[a]) continue;
    int32_t na = 0;
    float wa = 0.0f;
    for (int wi = 0; wi < D; ++wi) {
      int32_t eidx = worlds[wi].root_edge_map[a];
      if (eidx >= 0) {
        na += worlds[wi].edges[eidx].visits;
        wa += worlds[wi].edges[eidx].win_sum[root_viewer];
      }
    }
    float q = (na > 0) ? (wa / static_cast<float>(na)) : 0.0f;
    if (na > best_n ||
        (na == best_n && q > best_q + 1e-6f) ||
        (na == best_n && std::fabs(q - best_q) <= 1e-6f && root_priors[a] > best_p)) {
      best_n = na;
      best_q = q;
      best_p = root_priors[a];
      best_a = a;
    }
  }
  return best_a;
}

}  // namespace pokezero_mobile

extern "C" {

PZ_EXPORT void* pz_mobile_load_bytes(const uint8_t* data, int32_t len) {
  if (!data || len <= 0) return nullptr;
  auto model = std::make_unique<pokezero_mobile::PZ02Model>();
  if (!model->load_from_bytes(data, static_cast<size_t>(len))) {
    return nullptr;
  }
  return model.release();
}

PZ_EXPORT void* pz_mobile_load_file(const char* path) {
  if (!path) return nullptr;
  std::ifstream ifs(path, std::ios::binary | std::ios::ate);
  if (!ifs.is_open()) return nullptr;
  std::streamsize sz = ifs.tellg();
  if (sz <= 0 || sz > 64 * 1024 * 1024) return nullptr;
  ifs.seekg(0, std::ios::beg);
  std::vector<uint8_t> buf(static_cast<size_t>(sz));
  if (!ifs.read(reinterpret_cast<char*>(buf.data()), sz)) return nullptr;
  return pz_mobile_load_bytes(buf.data(), static_cast<int32_t>(buf.size()));
}

PZ_EXPORT void pz_mobile_free(void* handle) {
  delete static_cast<pokezero_mobile::PZ02Model*>(handle);
}

PZ_EXPORT int32_t pz_mobile_eval_raw(void* handle,
                                     const float* obs_global,
                                     const float* obs_cards,
                                     const uint8_t* legal_mask,
                                     float* out_logits,
                                     float* out_win_probs) {
  if (!handle || !obs_global || !obs_cards || !out_logits || !out_win_probs) return -1;
  auto* model = static_cast<pokezero_mobile::PZ02Model*>(handle);
  model->forward(obs_global, obs_cards, legal_mask, out_logits, out_win_probs);
  return 0;
}

// Returns 1 on valid action, 0 on PASS (no legal moves), < 0 on invalid handle/state.
// out_action[8]:
//   [0]=0: PASS
//   [0]=1: BUY_BOARD    ([1]=card_idx)
//   [0]=2: BUY_RESERVED ([1]=card_idx)
//   [0]=3: RESERVE_BOARD([1]=card_idx)
//   [0]=4: RESERVE_DECK ([1]=deck_stage 1..3)
//   [0]=5: TAKE_THREE   ([1]=count 1..3, [2..4]=colors)
//   [0]=6: TAKE_TWO     ([1]=color)
//   [0]=7: DISCARD      ([1..6]=counts for r,b,k,p,y,m)
//   [0]=8: EVOLVE       ([1]=from_card_idx, [2]=to_card_idx)
//   [0]=9: END_TURN
PZ_EXPORT int32_t pz_mobile_choose_action(void* handle,
                                          const pokezero_mobile::PZPublicState* pub_state,
                                          uint64_t rng_seed,
                                          int32_t num_worlds,
                                          int32_t total_sims,
                                          int32_t* out_action,
                                          float* out_root_win_probs) {
  if (!handle || !pub_state || !out_action) return -1;
  for (int i = 0; i < 8; ++i) out_action[i] = 0;
  auto* model = static_cast<pokezero_mobile::PZ02Model*>(handle);

  int D = std::clamp(static_cast<int>(num_worlds), 1, 16);
  int sims = std::clamp(static_cast<int>(total_sims), 0, 1024);

  pokezero_mobile::SplitMix64 rng(rng_seed);
  std::vector<pokezero::RLState> worlds;
  worlds.reserve(static_cast<size_t>(D));
  for (int w = 0; w < D; ++w) {
    pokezero::GameState gs{};
    if (!pokezero_mobile::reconstruct_determinized_state(*pub_state, rng.next_u32(), gs)) {
      return -2;
    }
    worlds.push_back(pokezero::RLState::from_game(gs));
  }

  try {
    if (pub_state->awaiting_discard) {
      int discard_counts[6] = {0, 0, 0, 0, 0, 0};
      int step_sims = sims;
      bool saved_win = false;
      while (worlds[0].gs.awaiting_discard && !worlds[0].gs.is_game_over) {
        int act_id = pokezero_mobile::run_mobile_search(
            *model, worlds, step_sims, saved_win ? nullptr : out_root_win_probs);
        saved_win = true;
        if (act_id < 62 || act_id >= 68) return -3;
        discard_counts[act_id - 62] += 1;
        for (int w = 0; w < D; ++w) {
          pokezero::apply_rl_action_in_place(worlds[w], act_id);
        }
      }
      out_action[0] = 7;
      for (int t = 0; t < 6; ++t) out_action[1 + t] = discard_counts[t];
      return 1;
    }

    int act_id = pokezero_mobile::run_mobile_search(*model, worlds, sims, out_root_win_probs);
    if (act_id < 0) {
      out_action[0] = 0;
      return 0;
    }
    pokezero::EngineAction eng = pokezero::decode_rl_action_to_engine(worlds[0], act_id);
    switch (eng.type) {
      case pokezero::kActBuyBoard:
        out_action[0] = 1;
        out_action[1] = eng.card_idx;
        return 1;
      case pokezero::kActBuyReserved:
        out_action[0] = 2;
        out_action[1] = eng.card_idx;
        return 1;
      case pokezero::kActReserveBoard:
        out_action[0] = 3;
        out_action[1] = eng.card_idx;
        return 1;
      case pokezero::kActReserveDeck:
        out_action[0] = 4;
        out_action[1] = eng.param;
        return 1;
      case pokezero::kActTakeThree:
        out_action[0] = 5;
        out_action[1] = eng.param;
        for (int i = 0; i < eng.param && i < 3; ++i) out_action[2 + i] = eng.vals[i];
        return 1;
      case pokezero::kActTakeTwo:
        out_action[0] = 6;
        out_action[1] = eng.param;
        return 1;
      case pokezero::kActEvolve:
        out_action[0] = 8;
        out_action[1] = eng.from_card_idx;
        out_action[2] = eng.card_idx;
        return 1;
      case pokezero::kActEndTurn:
        out_action[0] = 9;
        return 1;
      default:
        return -4;
    }
  } catch (...) {
    return -5;
  }
}

PZ_EXPORT int32_t pz_mobile_struct_size() {
  return static_cast<int32_t>(sizeof(pokezero_mobile::PZPublicState));
}

}  // extern "C"
