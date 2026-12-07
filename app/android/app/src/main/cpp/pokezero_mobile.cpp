// Zero-dependency C++17 ARM64 NEON inference + Fair Multi-World MaxN CRN-PUCT engine
// for Splendor: Pokémon (PokeZero-Uni PZ02, unified 2P/3P/4P).
//
// Reuses single-source-of-truth headers from train/cpp/{cards_data,engine,action_map,features}.hpp.
// Designed for Snapdragon 8 (arm64-v8a) via Android NDK + CMake, with portable scalar fallback
// for x86_64 host golden-vector verification against PyTorch FP16.

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <condition_variable>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <exception>
#include <fstream>
#include <functional>
#include <limits>
#include <memory>
#include <mutex>
#include <thread>
#include <vector>

#if defined(__AVX2__) && defined(__FMA__)
#include <immintrin.h>
#define PZ_HAS_AVX2 1
#else
#define PZ_HAS_AVX2 0
#endif

#if defined(__ARM_NEON) || defined(__aarch64__)
#include <arm_neon.h>
#if defined(__linux__)
#include <sys/auxv.h>
#ifndef HWCAP_ASIMDDP
#define HWCAP_ASIMDDP (1UL << 20)
#endif
#endif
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

// Fast vectorized GELU (Padé [7/6] tanh with 3-term odd erf fit; max err ~1.7e-4 over [-50, 50]).
inline void gelu_vec_f32(float* data, int n) {
  int i = 0;
#if PZ_HAS_NEON || PZ_HAS_AVX2
  constexpr float kC1 = 0.797457904f;
  constexpr float kC3 = 0.037050949f;
  constexpr float kC5 = -0.000358852f;
#endif
#if PZ_HAS_NEON
  const float32x4_t v_c1 = vdupq_n_f32(kC1);
  const float32x4_t v_c3 = vdupq_n_f32(kC3);
  const float32x4_t v_c5 = vdupq_n_f32(kC5);
  const float32x4_t v_lo = vdupq_n_f32(-4.5f);
  const float32x4_t v_hi = vdupq_n_f32(4.5f);
  const float32x4_t v_zlo = vdupq_n_f32(-4.9f);
  const float32x4_t v_zhi = vdupq_n_f32(4.9f);
  const float32x4_t v_p0 = vdupq_n_f32(135135.0f);
  const float32x4_t v_p1 = vdupq_n_f32(17325.0f);
  const float32x4_t v_p2 = vdupq_n_f32(378.0f);
  const float32x4_t v_q1 = vdupq_n_f32(62370.0f);
  const float32x4_t v_q2 = vdupq_n_f32(3150.0f);
  const float32x4_t v_q3 = vdupq_n_f32(28.0f);
  const float32x4_t v_half = vdupq_n_f32(0.5f);
  const float32x4_t v_one = vdupq_n_f32(1.0f);
  const float32x4_t v_zero = vdupq_n_f32(0.0f);
  const float32x4_t v_cut_hi = vdupq_n_f32(5.0f);
  const float32x4_t v_cut_lo = vdupq_n_f32(-5.0f);
  for (; i + 4 <= n; i += 4) {
    float32x4_t x = vld1q_f32(data + i);
    float32x4_t xc = vminq_f32(vmaxq_f32(x, v_lo), v_hi);
    float32x4_t xc2 = vmulq_f32(xc, xc);
    float32x4_t poly = vfmaq_f32(v_c1, xc2, vfmaq_f32(v_c3, xc2, v_c5));
    float32x4_t z = vminq_f32(vmaxq_f32(vmulq_f32(xc, poly), v_zlo), v_zhi);
    float32x4_t z2 = vmulq_f32(z, z);
    float32x4_t num = vmulq_f32(z, vfmaq_f32(v_p0, z2, vfmaq_f32(v_p1, z2, vaddq_f32(v_p2, z2))));
    float32x4_t den = vfmaq_f32(v_p0, z2, vfmaq_f32(v_q1, z2, vfmaq_f32(v_q2, z2, v_q3)));
    float32x4_t th = vdivq_f32(num, den);
    float32x4_t res = vmulq_f32(vmulq_f32(v_half, x), vaddq_f32(v_one, th));
    res = vbslq_f32(vcgeq_f32(x, v_cut_hi), x, res);
    res = vbslq_f32(vcleq_f32(x, v_cut_lo), v_zero, res);
    vst1q_f32(data + i, res);
  }
#elif PZ_HAS_AVX2
  const __m256 v_c1 = _mm256_set1_ps(kC1);
  const __m256 v_c3 = _mm256_set1_ps(kC3);
  const __m256 v_c5 = _mm256_set1_ps(kC5);
  const __m256 v_lo = _mm256_set1_ps(-4.5f);
  const __m256 v_hi = _mm256_set1_ps(4.5f);
  const __m256 v_zlo = _mm256_set1_ps(-4.9f);
  const __m256 v_zhi = _mm256_set1_ps(4.9f);
  const __m256 v_p0 = _mm256_set1_ps(135135.0f);
  const __m256 v_p1 = _mm256_set1_ps(17325.0f);
  const __m256 v_p2 = _mm256_set1_ps(378.0f);
  const __m256 v_q1 = _mm256_set1_ps(62370.0f);
  const __m256 v_q2 = _mm256_set1_ps(3150.0f);
  const __m256 v_q3 = _mm256_set1_ps(28.0f);
  const __m256 v_half = _mm256_set1_ps(0.5f);
  const __m256 v_one = _mm256_set1_ps(1.0f);
  const __m256 v_zero = _mm256_setzero_ps();
  const __m256 v_cut_hi = _mm256_set1_ps(5.0f);
  const __m256 v_cut_lo = _mm256_set1_ps(-5.0f);
  for (; i + 8 <= n; i += 8) {
    __m256 x = _mm256_loadu_ps(data + i);
    __m256 xc = _mm256_min_ps(_mm256_max_ps(x, v_lo), v_hi);
    __m256 xc2 = _mm256_mul_ps(xc, xc);
    __m256 poly = _mm256_fmadd_ps(xc2, _mm256_fmadd_ps(xc2, v_c5, v_c3), v_c1);
    __m256 z = _mm256_min_ps(_mm256_max_ps(_mm256_mul_ps(xc, poly), v_zlo), v_zhi);
    __m256 z2 = _mm256_mul_ps(z, z);
    __m256 num = _mm256_mul_ps(
        z, _mm256_fmadd_ps(z2, _mm256_fmadd_ps(z2, _mm256_add_ps(z2, v_p2), v_p1), v_p0));
    __m256 den = _mm256_fmadd_ps(z2, _mm256_fmadd_ps(z2, _mm256_fmadd_ps(z2, v_q3, v_q2), v_q1), v_p0);
    __m256 th = _mm256_div_ps(num, den);
    __m256 res = _mm256_mul_ps(_mm256_mul_ps(v_half, x), _mm256_add_ps(v_one, th));
    res = _mm256_blendv_ps(res, x, _mm256_cmp_ps(x, v_cut_hi, _CMP_GE_OQ));
    res = _mm256_blendv_ps(res, v_zero, _mm256_cmp_ps(x, v_cut_lo, _CMP_LE_OQ));
    _mm256_storeu_ps(data + i, res);
  }
#endif
  for (; i < n; ++i) {
    data[i] = gelu_f32(data[i]);
  }
}

inline void layer_norm(const float* x, const float* gamma, const float* beta,
                       float* out, int dim) {
  float mean = 0.0f;
  int i = 0;
#if PZ_HAS_NEON
  float32x4_t vsum = vdupq_n_f32(0.0f);
  for (; i + 4 <= dim; i += 4) vsum = vaddq_f32(vsum, vld1q_f32(x + i));
  mean = vaddvq_f32(vsum);
#elif PZ_HAS_AVX2
  __m256 vsum = _mm256_setzero_ps();
  for (; i + 8 <= dim; i += 8) vsum = _mm256_add_ps(vsum, _mm256_loadu_ps(x + i));
  __m128 hi = _mm256_extractf128_ps(vsum, 1);
  __m128 lo = _mm256_castps256_ps128(vsum);
  __m128 s = _mm_add_ps(lo, hi);
  s = _mm_hadd_ps(s, s);
  s = _mm_hadd_ps(s, s);
  mean = _mm_cvtss_f32(s);
#endif
  for (; i < dim; ++i) mean += x[i];
  mean /= static_cast<float>(dim);

  float var = 0.0f;
  i = 0;
#if PZ_HAS_NEON
  float32x4_t vmean = vdupq_n_f32(mean);
  float32x4_t vvar = vdupq_n_f32(0.0f);
  for (; i + 4 <= dim; i += 4) {
    float32x4_t d = vsubq_f32(vld1q_f32(x + i), vmean);
    vvar = vfmaq_f32(vvar, d, d);
  }
  var = vaddvq_f32(vvar);
#elif PZ_HAS_AVX2
  __m256 vmean = _mm256_set1_ps(mean);
  __m256 vvar = _mm256_setzero_ps();
  for (; i + 8 <= dim; i += 8) {
    __m256 d = _mm256_sub_ps(_mm256_loadu_ps(x + i), vmean);
    vvar = _mm256_fmadd_ps(d, d, vvar);
  }
  __m128 vhi = _mm256_extractf128_ps(vvar, 1);
  __m128 vlo = _mm256_castps256_ps128(vvar);
  __m128 vs = _mm_add_ps(vlo, vhi);
  vs = _mm_hadd_ps(vs, vs);
  vs = _mm_hadd_ps(vs, vs);
  var = _mm_cvtss_f32(vs);
#endif
  for (; i < dim; ++i) {
    float d = x[i] - mean;
    var += d * d;
  }
  var /= static_cast<float>(dim);
  float inv_std = 1.0f / std::sqrt(var + 1e-5f);

  i = 0;
#if PZ_HAS_NEON
  float32x4_t vinv = vdupq_n_f32(inv_std);
  for (; i + 4 <= dim; i += 4) {
    float32x4_t norm = vmulq_f32(vsubq_f32(vld1q_f32(x + i), vmean), vinv);
    vst1q_f32(out + i, vfmaq_f32(vld1q_f32(beta + i), norm, vld1q_f32(gamma + i)));
  }
#elif PZ_HAS_AVX2
  __m256 vinv = _mm256_set1_ps(inv_std);
  for (; i + 8 <= dim; i += 8) {
    __m256 norm = _mm256_mul_ps(_mm256_sub_ps(_mm256_loadu_ps(x + i), vmean), vinv);
    _mm256_storeu_ps(out + i, _mm256_fmadd_ps(norm, _mm256_loadu_ps(gamma + i), _mm256_loadu_ps(beta + i)));
  }
#endif
  for (; i < dim; ++i) {
    out[i] = (x[i] - mean) * inv_std * gamma[i] + beta[i];
  }
}

// ---------------- Runtime INT8 Quantization & Hardware-Dispatched Kernels ----------------
inline bool detect_int8_simd() {
  const char* force_fp32 = std::getenv("POKEZERO_FORCE_FP32");
  if (force_fp32 && force_fp32[0] == '1') return false;
#if PZ_HAS_NEON
#if defined(__APPLE__)
  return true;
#elif defined(__linux__)
  return (getauxval(AT_HWCAP) & HWCAP_ASIMDDP) != 0;
#else
  return false;
#endif
#elif PZ_HAS_AVX2
  return true;
#else
  return false;
#endif
}

inline int round_up_32(int n) { return (n + 31) & ~31; }

struct QuantLinear {
  int out_dim = 0;
  int in_dim = 0;
  int in_stride = 0;          // multiple of 32 for aligned AVX2/NEON vector loads
  std::vector<int8_t> w_q8;   // [out_dim, in_stride], strictly in [-127, 127]
  std::vector<float> scales;  // [out_dim]

  void quantize_from_f32(const std::vector<float>& w, int out_d, int in_d) {
    out_dim = out_d;
    in_dim = in_d;
    in_stride = round_up_32(in_d);
    w_q8.assign(static_cast<size_t>(out_d) * in_stride, 0);
    scales.resize(static_cast<size_t>(out_d));
    for (int o = 0; o < out_d; ++o) {
      const float* row = w.data() + static_cast<size_t>(o) * in_d;
      float max_abs = 0.0f;
      for (int k = 0; k < in_d; ++k) {
        float a = std::fabs(row[k]);
        if (a > max_abs) max_abs = a;
      }
      int8_t* dst = w_q8.data() + static_cast<size_t>(o) * in_stride;
      if (max_abs <= 1e-12f) {
        scales[o] = 0.0f;
      } else {
        scales[o] = max_abs / 127.0f;
        float inv = 127.0f / max_abs;
        for (int k = 0; k < in_d; ++k) {
          int q = static_cast<int>(std::lrintf(row[k] * inv));
          dst[k] = static_cast<int8_t>(std::clamp(q, -127, 127));
        }
      }
    }
  }
};

// Packs & dynamically quantizes active tokens into contiguous [n_valid, in_stride] int8 in [-127, 127].
inline void quantize_tokens_i8(const float* x_base, size_t x_stride,
                               const int* valid_indices, int n_valid, int in_dim,
                               int8_t* dst_q8, float* dst_scales, int in_stride) {
  for (int vi = 0; vi < n_valid; ++vi) {
    const float* src = x_base + static_cast<size_t>(valid_indices[vi]) * x_stride;
    int8_t* dst = dst_q8 + static_cast<size_t>(vi) * in_stride;
    float max_abs = 0.0f;
    int k = 0;
#if PZ_HAS_NEON
    float32x4_t vmax = vdupq_n_f32(0.0f);
    for (; k + 4 <= in_dim; k += 4) {
      vmax = vmaxq_f32(vmax, vabsq_f32(vld1q_f32(src + k)));
    }
    max_abs = vmaxvq_f32(vmax);
#elif PZ_HAS_AVX2
    const __m256 sign_mask = _mm256_set1_ps(-0.0f);
    __m256 vmax = _mm256_setzero_ps();
    for (; k + 8 <= in_dim; k += 8) {
      vmax = _mm256_max_ps(vmax, _mm256_andnot_ps(sign_mask, _mm256_loadu_ps(src + k)));
    }
    __m128 hi = _mm256_extractf128_ps(vmax, 1);
    __m128 lo = _mm256_castps256_ps128(vmax);
    __m128 m = _mm_max_ps(lo, hi);
    m = _mm_max_ps(m, _mm_movehl_ps(m, m));
    m = _mm_max_ss(m, _mm_shuffle_ps(m, m, 1));
    max_abs = _mm_cvtss_f32(m);
#endif
    for (; k < in_dim; ++k) {
      float a = std::fabs(src[k]);
      if (a > max_abs) max_abs = a;
    }
    if (max_abs <= 1e-12f) {
      dst_scales[vi] = 0.0f;
      std::memset(dst, 0, static_cast<size_t>(in_stride));
      continue;
    }
    dst_scales[vi] = max_abs / 127.0f;
    float inv = 127.0f / max_abs;
    k = 0;
#if PZ_HAS_NEON
    const float32x4_t vinv = vdupq_n_f32(inv);
    const int32x4_t vmin32 = vdupq_n_s32(-127);
    const int32x4_t vmax32 = vdupq_n_s32(127);
    for (; k + 16 <= in_dim; k += 16) {
      int32x4_t q0 = vminq_s32(vmaxq_s32(vcvtnq_s32_f32(vmulq_f32(vld1q_f32(src + k + 0), vinv)), vmin32), vmax32);
      int32x4_t q1 = vminq_s32(vmaxq_s32(vcvtnq_s32_f32(vmulq_f32(vld1q_f32(src + k + 4), vinv)), vmin32), vmax32);
      int32x4_t q2 = vminq_s32(vmaxq_s32(vcvtnq_s32_f32(vmulq_f32(vld1q_f32(src + k + 8), vinv)), vmin32), vmax32);
      int32x4_t q3 = vminq_s32(vmaxq_s32(vcvtnq_s32_f32(vmulq_f32(vld1q_f32(src + k + 12), vinv)), vmin32), vmax32);
      int16x8_t p01 = vcombine_s16(vqmovn_s32(q0), vqmovn_s32(q1));
      int16x8_t p23 = vcombine_s16(vqmovn_s32(q2), vqmovn_s32(q3));
      vst1q_s8(dst + k, vcombine_s8(vqmovn_s16(p01), vqmovn_s16(p23)));
    }
#elif PZ_HAS_AVX2
    const __m256 vinv = _mm256_set1_ps(inv);
    const __m256i vmin32 = _mm256_set1_epi32(-127);
    const __m256i vmax32 = _mm256_set1_epi32(127);
    for (; k + 16 <= in_dim; k += 16) {
      __m256i q0 = _mm256_cvtps_epi32(_mm256_mul_ps(_mm256_loadu_ps(src + k), vinv));
      __m256i q1 = _mm256_cvtps_epi32(_mm256_mul_ps(_mm256_loadu_ps(src + k + 8), vinv));
      q0 = _mm256_min_epi32(_mm256_max_epi32(q0, vmin32), vmax32);
      q1 = _mm256_min_epi32(_mm256_max_epi32(q1, vmin32), vmax32);
      __m128i q0_lo = _mm256_castsi256_si128(q0);
      __m128i q0_hi = _mm256_extracti128_si256(q0, 1);
      __m128i q1_lo = _mm256_castsi256_si128(q1);
      __m128i q1_hi = _mm256_extracti128_si256(q1, 1);
      __m128i p0 = _mm_packs_epi32(q0_lo, q0_hi);
      __m128i p1 = _mm_packs_epi32(q1_lo, q1_hi);
      _mm_storeu_si128(reinterpret_cast<__m128i*>(dst + k), _mm_packs_epi16(p0, p1));
    }
#endif
    for (; k < in_dim; ++k) {
      int q = static_cast<int>(std::lrintf(src[k] * inv));
      dst[k] = static_cast<int8_t>(std::clamp(q, -127, 127));
    }
    for (; k < in_stride; ++k) dst[k] = 0;
  }
}

#if PZ_HAS_NEON
__attribute__((target("+dotprod")))
void linear_batch_packed_q8_sdot(const int8_t* act_q8, const float* act_scales,
                                 const QuantLinear& ql, const float* bias,
                                 float* out_base, size_t out_stride,
                                 const int* valid_indices, int n_valid) {
  const int out_dim = ql.out_dim;
  const int in_stride = ql.in_stride;
  const int8_t* w_base = ql.w_q8.data();
  const float* w_scales = ql.scales.data();

  int o = 0;
  for (; o + 3 < out_dim; o += 4) {
    const int8_t* w0 = w_base + static_cast<size_t>(o + 0) * in_stride;
    const int8_t* w1 = w_base + static_cast<size_t>(o + 1) * in_stride;
    const int8_t* w2 = w_base + static_cast<size_t>(o + 2) * in_stride;
    const int8_t* w3 = w_base + static_cast<size_t>(o + 3) * in_stride;
    const float ws0 = w_scales[o + 0], ws1 = w_scales[o + 1], ws2 = w_scales[o + 2], ws3 = w_scales[o + 3];
    const float b0 = bias[o + 0], b1 = bias[o + 1], b2 = bias[o + 2], b3 = bias[o + 3];

    int vi = 0;
    for (; vi + 3 < n_valid; vi += 4) {
      const int8_t* x0 = act_q8 + static_cast<size_t>(vi + 0) * in_stride;
      const int8_t* x1 = act_q8 + static_cast<size_t>(vi + 1) * in_stride;
      const int8_t* x2 = act_q8 + static_cast<size_t>(vi + 2) * in_stride;
      const int8_t* x3 = act_q8 + static_cast<size_t>(vi + 3) * in_stride;
      int32x4_t a00 = vdupq_n_s32(0), a01 = vdupq_n_s32(0), a02 = vdupq_n_s32(0), a03 = vdupq_n_s32(0);
      int32x4_t a10 = vdupq_n_s32(0), a11 = vdupq_n_s32(0), a12 = vdupq_n_s32(0), a13 = vdupq_n_s32(0);
      int32x4_t a20 = vdupq_n_s32(0), a21 = vdupq_n_s32(0), a22 = vdupq_n_s32(0), a23 = vdupq_n_s32(0);
      int32x4_t a30 = vdupq_n_s32(0), a31 = vdupq_n_s32(0), a32 = vdupq_n_s32(0), a33 = vdupq_n_s32(0);
      for (int k = 0; k < in_stride; k += 16) {
        int8x16_t xv0 = vld1q_s8(x0 + k);
        int8x16_t xv1 = vld1q_s8(x1 + k);
        int8x16_t xv2 = vld1q_s8(x2 + k);
        int8x16_t xv3 = vld1q_s8(x3 + k);
        int8x16_t wv0 = vld1q_s8(w0 + k);
        a00 = vdotq_s32(a00, wv0, xv0);
        a01 = vdotq_s32(a01, wv0, xv1);
        a02 = vdotq_s32(a02, wv0, xv2);
        a03 = vdotq_s32(a03, wv0, xv3);
        int8x16_t wv1 = vld1q_s8(w1 + k);
        a10 = vdotq_s32(a10, wv1, xv0);
        a11 = vdotq_s32(a11, wv1, xv1);
        a12 = vdotq_s32(a12, wv1, xv2);
        a13 = vdotq_s32(a13, wv1, xv3);
        int8x16_t wv2 = vld1q_s8(w2 + k);
        a20 = vdotq_s32(a20, wv2, xv0);
        a21 = vdotq_s32(a21, wv2, xv1);
        a22 = vdotq_s32(a22, wv2, xv2);
        a23 = vdotq_s32(a23, wv2, xv3);
        int8x16_t wv3 = vld1q_s8(w3 + k);
        a30 = vdotq_s32(a30, wv3, xv0);
        a31 = vdotq_s32(a31, wv3, xv1);
        a32 = vdotq_s32(a32, wv3, xv2);
        a33 = vdotq_s32(a33, wv3, xv3);
      }
      const float as0 = act_scales[vi + 0], as1 = act_scales[vi + 1], as2 = act_scales[vi + 2], as3 = act_scales[vi + 3];
      float* d0 = out_base + static_cast<size_t>(valid_indices[vi + 0]) * out_stride + o;
      float* d1 = out_base + static_cast<size_t>(valid_indices[vi + 1]) * out_stride + o;
      float* d2 = out_base + static_cast<size_t>(valid_indices[vi + 2]) * out_stride + o;
      float* d3 = out_base + static_cast<size_t>(valid_indices[vi + 3]) * out_stride + o;
      d0[0] = b0 + static_cast<float>(vaddvq_s32(a00)) * (ws0 * as0);
      d0[1] = b1 + static_cast<float>(vaddvq_s32(a10)) * (ws1 * as0);
      d0[2] = b2 + static_cast<float>(vaddvq_s32(a20)) * (ws2 * as0);
      d0[3] = b3 + static_cast<float>(vaddvq_s32(a30)) * (ws3 * as0);
      d1[0] = b0 + static_cast<float>(vaddvq_s32(a01)) * (ws0 * as1);
      d1[1] = b1 + static_cast<float>(vaddvq_s32(a11)) * (ws1 * as1);
      d1[2] = b2 + static_cast<float>(vaddvq_s32(a21)) * (ws2 * as1);
      d1[3] = b3 + static_cast<float>(vaddvq_s32(a31)) * (ws3 * as1);
      d2[0] = b0 + static_cast<float>(vaddvq_s32(a02)) * (ws0 * as2);
      d2[1] = b1 + static_cast<float>(vaddvq_s32(a12)) * (ws1 * as2);
      d2[2] = b2 + static_cast<float>(vaddvq_s32(a22)) * (ws2 * as2);
      d2[3] = b3 + static_cast<float>(vaddvq_s32(a32)) * (ws3 * as2);
      d3[0] = b0 + static_cast<float>(vaddvq_s32(a03)) * (ws0 * as3);
      d3[1] = b1 + static_cast<float>(vaddvq_s32(a13)) * (ws1 * as3);
      d3[2] = b2 + static_cast<float>(vaddvq_s32(a23)) * (ws2 * as3);
      d3[3] = b3 + static_cast<float>(vaddvq_s32(a33)) * (ws3 * as3);
    }
    for (; vi < n_valid; ++vi) {
      const int8_t* x0 = act_q8 + static_cast<size_t>(vi) * in_stride;
      int32x4_t a0 = vdupq_n_s32(0), a1 = vdupq_n_s32(0), a2 = vdupq_n_s32(0), a3 = vdupq_n_s32(0);
      for (int k = 0; k < in_stride; k += 16) {
        int8x16_t xv = vld1q_s8(x0 + k);
        a0 = vdotq_s32(a0, vld1q_s8(w0 + k), xv);
        a1 = vdotq_s32(a1, vld1q_s8(w1 + k), xv);
        a2 = vdotq_s32(a2, vld1q_s8(w2 + k), xv);
        a3 = vdotq_s32(a3, vld1q_s8(w3 + k), xv);
      }
      const float as = act_scales[vi];
      float* d = out_base + static_cast<size_t>(valid_indices[vi]) * out_stride + o;
      d[0] = b0 + static_cast<float>(vaddvq_s32(a0)) * (ws0 * as);
      d[1] = b1 + static_cast<float>(vaddvq_s32(a1)) * (ws1 * as);
      d[2] = b2 + static_cast<float>(vaddvq_s32(a2)) * (ws2 * as);
      d[3] = b3 + static_cast<float>(vaddvq_s32(a3)) * (ws3 * as);
    }
  }
  for (; o < out_dim; ++o) {
    const int8_t* w0 = w_base + static_cast<size_t>(o) * in_stride;
    const float ws = w_scales[o], b = bias[o];
    for (int vi = 0; vi < n_valid; ++vi) {
      const int8_t* x0 = act_q8 + static_cast<size_t>(vi) * in_stride;
      int32x4_t a0 = vdupq_n_s32(0);
      for (int k = 0; k < in_stride; k += 16) {
        a0 = vdotq_s32(a0, vld1q_s8(w0 + k), vld1q_s8(x0 + k));
      }
      out_base[static_cast<size_t>(valid_indices[vi]) * out_stride + o] =
          b + static_cast<float>(vaddvq_s32(a0)) * (ws * act_scales[vi]);
    }
  }
}
#endif

#if PZ_HAS_AVX2
inline int32_t hsum_epi32_avx2(__m256i v) {
  __m128i hi = _mm256_extracti128_si256(v, 1);
  __m128i lo = _mm256_castsi256_si128(v);
  __m128i s = _mm_add_epi32(lo, hi);
  s = _mm_hadd_epi32(s, s);
  s = _mm_hadd_epi32(s, s);
  return _mm_cvtsi128_si32(s);
}

// Exact signed-signed int8 dot product via abs(x)*sign(w,x) -> ZERO int16 saturation
// since |x|, |w| <= 127 => |x0*w0 + x1*w1| <= 32258 < 32767 (bit-exact with ARM64 sdot!).
inline void linear_batch_packed_q8_avx2(const int8_t* act_q8, const float* act_scales,
                                        const QuantLinear& ql, const float* bias,
                                        float* out_base, size_t out_stride,
                                        const int* valid_indices, int n_valid) {
  const int out_dim = ql.out_dim;
  const int in_stride = ql.in_stride;
  const int8_t* w_base = ql.w_q8.data();
  const float* w_scales = ql.scales.data();
  const __m256i ones16 = _mm256_set1_epi16(1);

  int o = 0;
  for (; o + 1 < out_dim; o += 2) {
    const int8_t* w0 = w_base + static_cast<size_t>(o + 0) * in_stride;
    const int8_t* w1 = w_base + static_cast<size_t>(o + 1) * in_stride;
    const float ws0 = w_scales[o + 0], ws1 = w_scales[o + 1];
    const float b0 = bias[o + 0], b1 = bias[o + 1];

    int vi = 0;
    for (; vi + 3 < n_valid; vi += 4) {
      const int8_t* x0 = act_q8 + static_cast<size_t>(vi + 0) * in_stride;
      const int8_t* x1 = act_q8 + static_cast<size_t>(vi + 1) * in_stride;
      const int8_t* x2 = act_q8 + static_cast<size_t>(vi + 2) * in_stride;
      const int8_t* x3 = act_q8 + static_cast<size_t>(vi + 3) * in_stride;
      __m256i a00 = _mm256_setzero_si256(), a01 = _mm256_setzero_si256();
      __m256i a02 = _mm256_setzero_si256(), a03 = _mm256_setzero_si256();
      __m256i a10 = _mm256_setzero_si256(), a11 = _mm256_setzero_si256();
      __m256i a12 = _mm256_setzero_si256(), a13 = _mm256_setzero_si256();
      for (int k = 0; k < in_stride; k += 32) {
        __m256i wv0 = _mm256_loadu_si256(reinterpret_cast<const __m256i*>(w0 + k));
        __m256i wv1 = _mm256_loadu_si256(reinterpret_cast<const __m256i*>(w1 + k));

        __m256i xv = _mm256_loadu_si256(reinterpret_cast<const __m256i*>(x0 + k));
        __m256i ax = _mm256_abs_epi8(xv);
        a00 = _mm256_add_epi32(a00, _mm256_madd_epi16(_mm256_maddubs_epi16(ax, _mm256_sign_epi8(wv0, xv)), ones16));
        a10 = _mm256_add_epi32(a10, _mm256_madd_epi16(_mm256_maddubs_epi16(ax, _mm256_sign_epi8(wv1, xv)), ones16));

        xv = _mm256_loadu_si256(reinterpret_cast<const __m256i*>(x1 + k));
        ax = _mm256_abs_epi8(xv);
        a01 = _mm256_add_epi32(a01, _mm256_madd_epi16(_mm256_maddubs_epi16(ax, _mm256_sign_epi8(wv0, xv)), ones16));
        a11 = _mm256_add_epi32(a11, _mm256_madd_epi16(_mm256_maddubs_epi16(ax, _mm256_sign_epi8(wv1, xv)), ones16));

        xv = _mm256_loadu_si256(reinterpret_cast<const __m256i*>(x2 + k));
        ax = _mm256_abs_epi8(xv);
        a02 = _mm256_add_epi32(a02, _mm256_madd_epi16(_mm256_maddubs_epi16(ax, _mm256_sign_epi8(wv0, xv)), ones16));
        a12 = _mm256_add_epi32(a12, _mm256_madd_epi16(_mm256_maddubs_epi16(ax, _mm256_sign_epi8(wv1, xv)), ones16));

        xv = _mm256_loadu_si256(reinterpret_cast<const __m256i*>(x3 + k));
        ax = _mm256_abs_epi8(xv);
        a03 = _mm256_add_epi32(a03, _mm256_madd_epi16(_mm256_maddubs_epi16(ax, _mm256_sign_epi8(wv0, xv)), ones16));
        a13 = _mm256_add_epi32(a13, _mm256_madd_epi16(_mm256_maddubs_epi16(ax, _mm256_sign_epi8(wv1, xv)), ones16));
      }
      const float as0 = act_scales[vi + 0], as1 = act_scales[vi + 1], as2 = act_scales[vi + 2], as3 = act_scales[vi + 3];
      float* d0 = out_base + static_cast<size_t>(valid_indices[vi + 0]) * out_stride + o;
      float* d1 = out_base + static_cast<size_t>(valid_indices[vi + 1]) * out_stride + o;
      float* d2 = out_base + static_cast<size_t>(valid_indices[vi + 2]) * out_stride + o;
      float* d3 = out_base + static_cast<size_t>(valid_indices[vi + 3]) * out_stride + o;
      d0[0] = b0 + static_cast<float>(hsum_epi32_avx2(a00)) * (ws0 * as0);
      d0[1] = b1 + static_cast<float>(hsum_epi32_avx2(a10)) * (ws1 * as0);
      d1[0] = b0 + static_cast<float>(hsum_epi32_avx2(a01)) * (ws0 * as1);
      d1[1] = b1 + static_cast<float>(hsum_epi32_avx2(a11)) * (ws1 * as1);
      d2[0] = b0 + static_cast<float>(hsum_epi32_avx2(a02)) * (ws0 * as2);
      d2[1] = b1 + static_cast<float>(hsum_epi32_avx2(a12)) * (ws1 * as2);
      d3[0] = b0 + static_cast<float>(hsum_epi32_avx2(a03)) * (ws0 * as3);
      d3[1] = b1 + static_cast<float>(hsum_epi32_avx2(a13)) * (ws1 * as3);
    }
    for (; vi < n_valid; ++vi) {
      const int8_t* x0 = act_q8 + static_cast<size_t>(vi) * in_stride;
      __m256i a0 = _mm256_setzero_si256(), a1 = _mm256_setzero_si256();
      for (int k = 0; k < in_stride; k += 32) {
        __m256i xv = _mm256_loadu_si256(reinterpret_cast<const __m256i*>(x0 + k));
        __m256i ax = _mm256_abs_epi8(xv);
        __m256i wv0 = _mm256_loadu_si256(reinterpret_cast<const __m256i*>(w0 + k));
        __m256i wv1 = _mm256_loadu_si256(reinterpret_cast<const __m256i*>(w1 + k));
        a0 = _mm256_add_epi32(a0, _mm256_madd_epi16(_mm256_maddubs_epi16(ax, _mm256_sign_epi8(wv0, xv)), ones16));
        a1 = _mm256_add_epi32(a1, _mm256_madd_epi16(_mm256_maddubs_epi16(ax, _mm256_sign_epi8(wv1, xv)), ones16));
      }
      const float as = act_scales[vi];
      float* d = out_base + static_cast<size_t>(valid_indices[vi]) * out_stride + o;
      d[0] = b0 + static_cast<float>(hsum_epi32_avx2(a0)) * (ws0 * as);
      d[1] = b1 + static_cast<float>(hsum_epi32_avx2(a1)) * (ws1 * as);
    }
  }
  for (; o < out_dim; ++o) {
    const int8_t* w0 = w_base + static_cast<size_t>(o) * in_stride;
    const float ws = w_scales[o], b = bias[o];
    for (int vi = 0; vi < n_valid; ++vi) {
      const int8_t* x0 = act_q8 + static_cast<size_t>(vi) * in_stride;
      __m256i a0 = _mm256_setzero_si256();
      for (int k = 0; k < in_stride; k += 32) {
        __m256i xv = _mm256_loadu_si256(reinterpret_cast<const __m256i*>(x0 + k));
        __m256i ax = _mm256_abs_epi8(xv);
        __m256i wv0 = _mm256_loadu_si256(reinterpret_cast<const __m256i*>(w0 + k));
        a0 = _mm256_add_epi32(a0, _mm256_madd_epi16(_mm256_maddubs_epi16(ax, _mm256_sign_epi8(wv0, xv)), ones16));
      }
      out_base[static_cast<size_t>(valid_indices[vi]) * out_stride + o] =
          b + static_cast<float>(hsum_epi32_avx2(a0)) * (ws * act_scales[vi]);
    }
  }
}
#endif

// ---------------- Sharded Public-State NN Evaluation Cache ----------------
// Keyed STRICTLY by exact (obs_global, present obs_cards, legal_mask) output of encode_obs(),
// guaranteeing zero hidden-deck / opponent-blind-reserve leakage by construction.
struct NNCacheKey {
  uint64_t h1 = 0;
  uint64_t h2 = 0;
  uint64_t mask_lo = 0;
  uint32_t mask_hi = 0;

  bool operator==(const NNCacheKey& o) const {
    return h1 == o.h1 && h2 == o.h2 && mask_lo == o.mask_lo && mask_hi == o.mask_hi;
  }
};

inline void mix128(uint64_t& h1, uint64_t& h2, uint64_t v) {
  h1 ^= v + 0x9E3779B97F4A7C15ULL + (h1 << 6) + (h1 >> 2);
  h1 *= 0xBF58476D1CE4E5B9ULL;
  h1 ^= h1 >> 31;
  h2 ^= (v * 0x94D049BB133111EBULL) + 0x517CC1B727220A95ULL;
  h2 = (h2 << 27) | (h2 >> 37);
  h2 *= 0x2545F4914F6CDD1DULL;
}

inline uint32_t canon_f32_bits(float v) {
  uint32_t b = 0;
  std::memcpy(&b, &v, sizeof(uint32_t));
  return (b == 0x80000000u) ? 0u : b;
}

inline NNCacheKey compute_obs_cache_key(const float obs_global[kGlobalDim],
                                        const float obs_cards[kNumCardSlots * kCardFeatDim],
                                        const uint8_t legal_mask[kNumActions]) {
  uint64_t h1 = 0x243F6A8885A308D3ULL;
  uint64_t h2 = 0x13198A2E03707344ULL;

  // Pack pairs of float32 bits into uint64_t for 2x faster hashing.
  static_assert(kGlobalDim % 2 == 0, "kGlobalDim must be even");
  for (int i = 0; i < kGlobalDim; i += 2) {
    uint64_t w = static_cast<uint64_t>(canon_f32_bits(obs_global[i])) |
                 (static_cast<uint64_t>(canon_f32_bits(obs_global[i + 1])) << 32);
    mix128(h1, h2, w);
  }

  static_assert(kCardFeatDim % 2 == 0, "kCardFeatDim must be even");
  uint32_t present_bits = 0;
  for (int s = 0; s < kNumCardSlots; ++s) {
    const float* cf = obs_cards + static_cast<size_t>(s) * kCardFeatDim;
    if (cf[0] <= 0.5f) continue;
    present_bits |= (1u << s);
    mix128(h1, h2, static_cast<uint64_t>(s) ^ 0xA5A5A5A55A5A5A5AULL);
    for (int i = 0; i < kCardFeatDim; i += 2) {
      uint64_t w = static_cast<uint64_t>(canon_f32_bits(cf[i])) |
                   (static_cast<uint64_t>(canon_f32_bits(cf[i + 1])) << 32);
      mix128(h1, h2, w);
    }
  }
  mix128(h1, h2, present_bits);

  uint64_t mlo = 0;
  uint32_t mhi = 0;
  if (legal_mask) {
    for (int a = 0; a < 64; ++a) {
      if (legal_mask[a]) mlo |= (1ULL << a);
    }
    for (int a = 64; a < kNumActions; ++a) {
      if (legal_mask[a]) mhi |= (1u << (a - 64));
    }
  } else {
    mlo = ~0ULL;
    mhi = (1u << (kNumActions - 64)) - 1u;
  }
  mix128(h1, h2, mlo);
  mix128(h1, h2, mhi);
  return {h1, h2, mlo, mhi};
}

// 64 shards x 64 sets x 2 ways = 8,192 entries (~3.0 MB RAM), thread-safe & low contention.
class PublicNNCache {
 public:
  static constexpr int kNumShards = 64;
  static constexpr int kSetsPerShard = 64;

  struct Entry {
    bool valid = false;
    NNCacheKey key{};
    float priors[kNumActions]{};
    float win_probs[kMaxSeats]{};
  };

  struct Set2Way {
    Entry ways[2]{};
    uint8_t next_victim = 0;
  };

  struct Shard {
    std::mutex mtx;
    std::vector<Set2Way> sets;
    Shard() : sets(kSetsPerShard) {}
  };

  PublicNNCache() {
    for (int i = 0; i < kNumShards; ++i) {
      shards_[i] = std::make_unique<Shard>();
    }
  }

  bool lookup(const NNCacheKey& key, float out_priors[kNumActions],
              float out_win_probs[kMaxSeats]) const {
    const int sidx = static_cast<int>(key.h1 & (kNumShards - 1));
    const int set_i = static_cast<int>((key.h1 >> 6) & (kSetsPerShard - 1));
    Shard& sh = *shards_[sidx];
    std::lock_guard<std::mutex> lk(sh.mtx);
    const Set2Way& st = sh.sets[set_i];
    for (int w = 0; w < 2; ++w) {
      if (st.ways[w].valid && st.ways[w].key == key) {
        std::memcpy(out_priors, st.ways[w].priors, sizeof(float) * kNumActions);
        std::memcpy(out_win_probs, st.ways[w].win_probs, sizeof(float) * kMaxSeats);
        return true;
      }
    }
    return false;
  }

  void insert(const NNCacheKey& key, const float priors[kNumActions],
              const float win_probs[kMaxSeats]) {
    const int sidx = static_cast<int>(key.h1 & (kNumShards - 1));
    const int set_i = static_cast<int>((key.h1 >> 6) & (kSetsPerShard - 1));
    Shard& sh = *shards_[sidx];
    std::lock_guard<std::mutex> lk(sh.mtx);
    Set2Way& st = sh.sets[set_i];
    int slot = -1;
    for (int w = 0; w < 2; ++w) {
      if (st.ways[w].valid && st.ways[w].key == key) {
        slot = w;
        break;
      }
      if (!st.ways[w].valid && slot < 0) slot = w;
    }
    if (slot < 0) {
      slot = st.next_victim;
      st.next_victim ^= 1u;
    }
    Entry& e = st.ways[slot];
    e.valid = true;
    e.key = key;
    std::memcpy(e.priors, priors, sizeof(float) * kNumActions);
    std::memcpy(e.win_probs, win_probs, sizeof(float) * kMaxSeats);
  }

  void clear() {
    for (int i = 0; i < kNumShards; ++i) {
      Shard& sh = *shards_[i];
      std::lock_guard<std::mutex> lk(sh.mtx);
      for (auto& st : sh.sets) {
        st.ways[0].valid = false;
        st.ways[1].valid = false;
        st.next_victim = 0;
      }
    }
  }

 private:
  std::array<std::unique_ptr<Shard>, kNumShards> shards_;
};

// ---------------- Persistent Coordinator-Driven Worker Pool ----------------
// Runs D independent world tasks across up to 4 threads (calling thread = tid 0,
// plus up to 3 persistent worker threads). Workers NEVER wait on each other,
// guaranteeing zero deadlock for any D in [1..16] and any pool size.
class MobileThreadPool {
 public:
  explicit MobileThreadPool(int desired_threads) {
    num_threads_ = std::clamp(desired_threads, 1, 8);
    int bg = num_threads_ - 1;
    workers_.reserve(static_cast<size_t>(bg));
    for (int t = 0; t < bg; ++t) {
      const int tid = t + 1;
      workers_.emplace_back([this, tid]() { worker_loop(tid); });
    }
  }

  ~MobileThreadPool() {
    {
      std::lock_guard<std::mutex> lk(mtx_);
      stop_ = true;
    }
    cv_start_.notify_all();
    for (auto& th : workers_) {
      if (th.joinable()) th.join();
    }
  }

  int num_threads() const { return num_threads_; }

  template <typename Fn>
  void parallel_for(int n_tasks, Fn&& fn) {
    if (n_tasks <= 0) return;
    if (n_tasks == 1 || num_threads_ <= 1) {
      for (int i = 0; i < n_tasks; ++i) fn(i, 0);
      return;
    }
    const int bg = static_cast<int>(workers_.size());
    std::function<void(int, int)> task_ref = [&](int idx, int tid) { fn(idx, tid); };
    {
      std::lock_guard<std::mutex> lk(mtx_);
      cur_fn_ = &task_ref;
      total_tasks_ = n_tasks;
      next_task_.store(0, std::memory_order_relaxed);
      remaining_workers_ = bg;
      first_exc_ = nullptr;
      ++generation_;
    }
    cv_start_.notify_all();

    // Calling thread participates as tid = 0 with direct pointer; capture any exception so
    // we ALWAYS wait for every worker before task_ref leaves scope.
    try {
      run_tasks(0, &task_ref, n_tasks);
    } catch (...) {
      capture_exception(std::current_exception());
    }

    // Wait until EVERY background worker has finished this generation before task_ref leaves scope.
    std::exception_ptr err = nullptr;
    {
      std::unique_lock<std::mutex> lk(mtx_);
      cv_done_.wait(lk, [&]() { return remaining_workers_ == 0; });
      cur_fn_ = nullptr;
      total_tasks_ = 0;
      err = first_exc_;
      first_exc_ = nullptr;
    }
    if (err) std::rethrow_exception(err);
  }

 private:
  void capture_exception(std::exception_ptr ep) {
    std::lock_guard<std::mutex> lk(mtx_);
    if (!first_exc_) first_exc_ = ep;
  }

  void run_tasks(int tid, const std::function<void(int, int)>* fn, int total) {
    while (true) {
      int idx = next_task_.fetch_add(1, std::memory_order_relaxed);
      if (idx >= total) break;
      (*fn)(idx, tid);
    }
  }

  void worker_loop(int tid) {
    uint64_t seen_gen = 0;
    while (true) {
      const std::function<void(int, int)>* fn = nullptr;
      int total = 0;
      {
        std::unique_lock<std::mutex> lk(mtx_);
        cv_start_.wait(lk, [&]() { return stop_ || generation_ != seen_gen; });
        if (stop_) return;
        seen_gen = generation_;
        fn = cur_fn_;
        total = total_tasks_;
      }
      if (fn && total > 0) {
        try {
          run_tasks(tid, fn, total);
        } catch (...) {
          capture_exception(std::current_exception());
        }
      }
      {
        std::lock_guard<std::mutex> lk(mtx_);
        if (--remaining_workers_ == 0) {
          cv_done_.notify_one();
        }
      }
    }
  }

  int num_threads_ = 1;
  std::vector<std::thread> workers_;
  std::mutex mtx_;
  std::condition_variable cv_start_;
  std::condition_variable cv_done_;
  bool stop_ = false;
  uint64_t generation_ = 0;
  const std::function<void(int, int)>* cur_fn_ = nullptr;
  int total_tasks_ = 0;
  int remaining_workers_ = 0;
  std::exception_ptr first_exc_ = nullptr;
  std::atomic<int> next_task_{0};
};

inline int detect_worker_threads() {
  const char* env = std::getenv("POKEZERO_THREADS");
  if (env && env[0] != '\0') {
    int v = std::atoi(env);
    if (v >= 1 && v <= 8) return v;
  }
  unsigned int hw = std::thread::hardware_concurrency();
  int cores = (hw > 0) ? static_cast<int>(hw) : 4;
  return std::clamp(cores, 1, 4);
}

// ---------------- PZ02 Neural Network Weights & Forward ----------------
struct LayerWeights {
  std::vector<float> ln1_w, ln1_b;
  std::vector<float> qkv_w, qkv_b;
  std::vector<float> out_w, out_b;
  std::vector<float> ln2_w, ln2_b;
  std::vector<float> ff1_w, ff1_b;
  std::vector<float> ff2_w, ff2_b;

  // Populated when INT8 SIMD acceleration is active (replaces FP32 copies to fit mobile L2 cache).
  QuantLinear qkv_q8;
  QuantLinear out_q8;
  QuantLinear ff1_q8;
  QuantLinear ff2_q8;
};

struct PZ02Model {
  int d_model = 0;
  int n_heads = 0;
  int head_dim = 0;
  int n_layers = 0;
  int d_ff = 0;
  bool use_int8 = false;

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

  // Preallocated per-thread scratch workspace (zero per-eval heap allocations)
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
    std::vector<int8_t> act_q8;  // [27, max(round_up_32(D), round_up_32(d_ff))]
    std::array<float, kMaxSeqLen> act_scales{};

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
      int max_stride = std::max(round_up_32(d), round_up_32(d_ff_));
      act_q8.resize(static_cast<size_t>(kMaxSeqLen) * max_stride);
    }
  };
  mutable Workspace default_ws;
  mutable std::vector<Workspace> thread_ws;
  mutable std::unique_ptr<MobileThreadPool> pool;
  mutable PublicNNCache nn_cache;
  mutable std::atomic<uint64_t> stat_nn_evals{0};
  mutable std::atomic<uint64_t> stat_cache_hits{0};
  mutable std::atomic<uint64_t> stat_dag_hits{0};
  mutable std::atomic<uint64_t> stat_early_stops{0};

  void clear_cache_and_stats() const {
    nn_cache.clear();
    stat_nn_evals.store(0, std::memory_order_relaxed);
    stat_cache_hits.store(0, std::memory_order_relaxed);
    stat_dag_hits.store(0, std::memory_order_relaxed);
    stat_early_stops.store(0, std::memory_order_relaxed);
  }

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

    use_int8 = detect_int8_simd();
    if (use_int8) {
      for (int l = 0; l < n_layers; ++l) {
        auto& lw = layers[l];
        lw.qkv_q8.quantize_from_f32(lw.qkv_w, 3 * d_model, d_model);
        lw.out_q8.quantize_from_f32(lw.out_w, d_model, d_model);
        lw.ff1_q8.quantize_from_f32(lw.ff1_w, d_ff, d_model);
        lw.ff2_q8.quantize_from_f32(lw.ff2_w, d_model, d_ff);
        // Free FP32 copies of the 4 heavy Transformer matrices to keep RAM & L2 working set tiny.
        std::vector<float>().swap(lw.qkv_w);
        std::vector<float>().swap(lw.out_w);
        std::vector<float>().swap(lw.ff1_w);
        std::vector<float>().swap(lw.ff2_w);
      }
    }

    default_ws.init(d_model, d_ff);
    int n_threads = detect_worker_threads();
    pool = std::make_unique<MobileThreadPool>(n_threads);
    thread_ws.resize(static_cast<size_t>(n_threads));
    for (int t = 0; t < n_threads; ++t) {
      thread_ws[t].init(d_model, d_ff);
    }
    return true;
  }

  void forward(const float obs_global[kGlobalDim],
               const float obs_cards[kNumCardSlots * kCardFeatDim],
               const uint8_t legal_mask[kNumActions],
               float out_logits[kNumActions],
               float out_win_probs[kMaxSeats]) const {
    forward_with_ws(obs_global, obs_cards, legal_mask, out_logits, out_win_probs, default_ws);
  }

  void forward_with_ws(const float obs_global[kGlobalDim],
                       const float obs_cards[kNumCardSlots * kCardFeatDim],
                       const uint8_t legal_mask[kNumActions],
                       float out_logits[kNumActions],
                       float out_win_probs[kMaxSeats],
                       Workspace& ws) const {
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
    gelu_vec_f32(ws.x.data(), D);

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
      gelu_vec_f32(dst, D);
    }

    auto run_linear_valid = [&](const float* x_base, size_t x_stride,
                                const std::vector<float>& w_f32, const QuantLinear& w_q8,
                                const float* b, float* out_base, size_t out_stride,
                                int in_dim, int out_dim) {
      if (use_int8) {
        quantize_tokens_i8(x_base, x_stride, valid_indices, n_valid, in_dim,
                           ws.act_q8.data(), ws.act_scales.data(), w_q8.in_stride);
#if PZ_HAS_NEON
        linear_batch_packed_q8_sdot(ws.act_q8.data(), ws.act_scales.data(), w_q8, b,
                                    out_base, out_stride, valid_indices, n_valid);
#elif PZ_HAS_AVX2
        linear_batch_packed_q8_avx2(ws.act_q8.data(), ws.act_scales.data(), w_q8, b,
                                    out_base, out_stride, valid_indices, n_valid);
#endif
      } else {
        linear_batch_valid(x_base, x_stride, w_f32.data(), b, out_base, out_stride,
                           valid_indices, n_valid, in_dim, out_dim);
      }
    };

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
      run_linear_valid(ws.norm_x.data(), D, lw.qkv_w, lw.qkv_q8, lw.qkv_b.data(),
                       ws.qkv.data(), 3 * D, D, 3 * D);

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
            int k = 0;
#if PZ_HAS_NEON
            float32x4_t vw = vdupq_n_f32(w_att);
            for (; k + 4 <= HD; k += 4) {
              vst1q_f32(out_h + k, vfmaq_f32(vld1q_f32(out_h + k), vw, vld1q_f32(vh + k)));
            }
#elif PZ_HAS_AVX2
            __m256 vw = _mm256_set1_ps(w_att);
            for (; k + 8 <= HD; k += 8) {
              _mm256_storeu_ps(out_h + k, _mm256_fmadd_ps(vw, _mm256_loadu_ps(vh + k), _mm256_loadu_ps(out_h + k)));
            }
#endif
            for (; k < HD; ++k) {
              out_h[k] += w_att * vh[k];
            }
          }
        }
      }

      // Weight-stationary Out projection (quantizes ws.attn_out directly!) + Residual 1 + LN2
      run_linear_valid(ws.attn_out.data(), D, lw.out_w, lw.out_q8, lw.out_b.data(),
                       ws.norm_x.data(), D, D, D);
      for (int vi = 0; vi < n_valid; ++vi) {
        int tok = valid_indices[vi];
        float* x_tok = ws.x.data() + static_cast<size_t>(tok) * D;
        const float* o_tok = ws.norm_x.data() + static_cast<size_t>(tok) * D;
        for (int i = 0; i < D; ++i) x_tok[i] += o_tok[i];
        layer_norm(x_tok, lw.ln2_w.data(), lw.ln2_b.data(),
                   ws.norm_x.data() + static_cast<size_t>(tok) * D, D);
      }
      // Weight-stationary FFN1 -> SIMD GELU -> FFN2 + Residual 2
      run_linear_valid(ws.norm_x.data(), D, lw.ff1_w, lw.ff1_q8, lw.ff1_b.data(),
                       ws.ff_hid.data(), d_ff, D, d_ff);
      for (int vi = 0; vi < n_valid; ++vi) {
        float* fh = ws.ff_hid.data() + static_cast<size_t>(valid_indices[vi]) * d_ff;
        gelu_vec_f32(fh, d_ff);
      }
      run_linear_valid(ws.ff_hid.data(), d_ff, lw.ff2_w, lw.ff2_q8, lw.ff2_b.data(),
                       ws.norm_x.data(), D, d_ff, D);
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

// Exact in-world RLState hash & equality for cycle-free DAG transposition sharing.
// Preserves purchased[] order (required by find_evolve_source_card) and includes last_progress_turn.
inline uint64_t hash_rl_state_in_world(const RLState& rs) {
  const GameState& st = rs.gs;
  uint64_t h = 0x9E3779B97F4A7C15ULL;
  auto mix = [&](uint64_t v) {
    h ^= v + 0x9E3779B97F4A7C15ULL + (h << 6) + (h >> 2);
    h *= 0xBF58476D1CE4E5B9ULL;
    h ^= h >> 31;
  };
  uint64_t meta = static_cast<uint64_t>(st.num_players) |
                  (static_cast<uint64_t>(st.current_player) << 4) |
                  (static_cast<uint64_t>(st.round_start_index) << 8) |
                  (static_cast<uint64_t>(st.turn_number) << 12) |
                  (static_cast<uint64_t>(st.last_progress_turn) << 28) |
                  (static_cast<uint64_t>(static_cast<uint8_t>(st.end_triggered_by)) << 44) |
                  (static_cast<uint64_t>(st.evolve_from_reserved ? 1u : 0u) << 52) |
                  (static_cast<uint64_t>(st.is_game_over ? 1u : 0u) << 53) |
                  (static_cast<uint64_t>(st.awaiting_discard ? 1u : 0u) << 54) |
                  (static_cast<uint64_t>(st.awaiting_evolve ? 1u : 0u) << 55) |
                  (static_cast<uint64_t>(rs.pending_discard_count) << 56);
  mix(meta);
  uint64_t pool_w = 0;
  for (int t = 0; t < 6; ++t) {
    pool_w |= static_cast<uint64_t>(static_cast<uint8_t>(st.token_pool[t])) << (t * 8);
  }
  mix(pool_w);
  if (rs.pending_discard_count > 0) {
    uint64_t pd_w = 0;
    for (int t = 0; t < 6; ++t) {
      pd_w |= static_cast<uint64_t>(static_cast<uint8_t>(rs.pending_discard[t])) << (t * 8);
    }
    mix(pd_w);
  }
  for (int p = 0; p < kNumPiles; ++p) {
    const DeckState& dk = st.decks[p];
    uint64_t dw = static_cast<uint64_t>(static_cast<uint8_t>(dk.face_up[0])) |
                  (static_cast<uint64_t>(static_cast<uint8_t>(dk.face_up[1])) << 8) |
                  (static_cast<uint64_t>(static_cast<uint8_t>(dk.face_up[2])) << 16) |
                  (static_cast<uint64_t>(static_cast<uint8_t>(dk.face_up[3])) << 24) |
                  (static_cast<uint64_t>(dk.draw_head) << 32) |
                  (static_cast<uint64_t>(dk.draw_tail) << 40);
    mix(dw);
  }
  for (int p = 0; p < st.num_players; ++p) {
    const PlayerState& pl = st.players[p];
    uint64_t pw = 0;
    for (int t = 0; t < 6; ++t) {
      pw |= static_cast<uint64_t>(static_cast<uint8_t>(pl.tokens[t])) << (t * 8);
    }
    pw |= static_cast<uint64_t>(pl.blind_mask) << 48;
    pw |= static_cast<uint64_t>(pl.reserved_len) << 56;
    mix(pw);
    uint64_t rw = static_cast<uint64_t>(pl.purchased_len) |
                  (static_cast<uint64_t>(pl.evolved_len) << 8) |
                  (static_cast<uint64_t>(static_cast<uint8_t>(pl.reserved[0])) << 16) |
                  (static_cast<uint64_t>(static_cast<uint8_t>(pl.reserved[1])) << 24) |
                  (static_cast<uint64_t>(static_cast<uint8_t>(pl.reserved[2])) << 32);
    mix(rw);
    for (uint8_t i = 0; i < pl.purchased_len; ++i) {
      mix(static_cast<uint64_t>(static_cast<uint8_t>(pl.purchased[i])) ^ (static_cast<uint64_t>(i) << 8));
    }
    for (uint8_t i = 0; i < pl.evolved_len; ++i) {
      mix(static_cast<uint64_t>(static_cast<uint8_t>(pl.evolved[i])) ^ (static_cast<uint64_t>(i) << 8) ^ 0xFF0000ULL);
    }
  }
  return h ? h : 1ULL;
}

inline bool rl_state_equal_in_world(const RLState& a, const RLState& b) {
  const GameState& ga = a.gs;
  const GameState& gb = b.gs;
  if (ga.num_players != gb.num_players || ga.current_player != gb.current_player ||
      ga.round_start_index != gb.round_start_index || ga.turn_number != gb.turn_number ||
      ga.last_progress_turn != gb.last_progress_turn || ga.end_triggered_by != gb.end_triggered_by ||
      ga.evolve_from_reserved != gb.evolve_from_reserved || ga.is_game_over != gb.is_game_over ||
      ga.awaiting_discard != gb.awaiting_discard || ga.awaiting_evolve != gb.awaiting_evolve ||
      a.pending_discard_count != b.pending_discard_count) {
    return false;
  }
  if (std::memcmp(ga.token_pool, gb.token_pool, sizeof(ga.token_pool)) != 0) return false;
  if (a.pending_discard_count > 0 &&
      std::memcmp(a.pending_discard, b.pending_discard, sizeof(a.pending_discard)) != 0) {
    return false;
  }
  for (int p = 0; p < kNumPiles; ++p) {
    const DeckState& da = ga.decks[p];
    const DeckState& db = gb.decks[p];
    if (da.draw_head != db.draw_head || da.draw_tail != db.draw_tail) return false;
    if (std::memcmp(da.face_up, db.face_up, sizeof(da.face_up)) != 0) return false;
  }
  for (int p = 0; p < ga.num_players; ++p) {
    const PlayerState& pa = ga.players[p];
    const PlayerState& pb = gb.players[p];
    if (pa.purchased_len != pb.purchased_len || pa.evolved_len != pb.evolved_len ||
        pa.reserved_len != pb.reserved_len || pa.blind_mask != pb.blind_mask) {
      return false;
    }
    if (std::memcmp(pa.tokens, pb.tokens, sizeof(pa.tokens)) != 0) return false;
    if (pa.reserved_len > 0 &&
        std::memcmp(pa.reserved, pb.reserved, pa.reserved_len) != 0) {
      return false;
    }
    if (pa.purchased_len > 0 &&
        std::memcmp(pa.purchased, pb.purchased, pa.purchased_len) != 0) {
      return false;
    }
    if (pa.evolved_len > 0 &&
        std::memcmp(pa.evolved, pb.evolved, pa.evolved_len) != 0) {
      return false;
    }
  }
  return true;
}

struct TTEntry {
  uint64_t hash = 0;
  int32_t node_idx = -1;
};

struct WorldTree {
  std::vector<TreeNode> nodes;
  std::vector<TreeEdge> edges;
  std::array<int32_t, kNumActions> root_edge_map;
  std::vector<TTEntry> tt;
  size_t tt_count = 0;

  void tt_rehash(size_t new_cap) {
    std::vector<TTEntry> next(new_cap);
    const size_t mask = new_cap - 1;
    for (const auto& e : tt) {
      if (e.node_idx < 0) continue;
      size_t idx = static_cast<size_t>(e.hash) & mask;
      while (next[idx].node_idx >= 0) idx = (idx + 1) & mask;
      next[idx] = e;
    }
    tt.swap(next);
  }

  int32_t find_or_create_node(const RLState& next_rs, bool& out_dag_hit) {
    uint64_t h = hash_rl_state_in_world(next_rs);
    const size_t mask = tt.size() - 1;
    size_t idx = static_cast<size_t>(h) & mask;
    while (tt[idx].node_idx >= 0) {
      if (tt[idx].hash == h && rl_state_equal_in_world(nodes[tt[idx].node_idx].state, next_rs)) {
        out_dag_hit = true;
        return tt[idx].node_idx;
      }
      idx = (idx + 1) & mask;
    }
    out_dag_hit = false;
    TreeNode child{};
    child.state = next_rs;
    child.player = next_rs.gs.current_player;
    child.is_terminal = next_rs.gs.is_game_over;
    if (child.is_terminal) terminal_win_shares(next_rs.gs, child.terminal_val_abs);
    int32_t nidx = static_cast<int32_t>(nodes.size());
    nodes.push_back(child);
    if ((tt_count + 1) * 2 >= tt.size()) {
      tt_rehash(tt.size() * 2);
      const size_t m2 = tt.size() - 1;
      idx = static_cast<size_t>(h) & m2;
      while (tt[idx].node_idx >= 0) idx = (idx + 1) & m2;
    }
    tt[idx] = {h, nidx};
    ++tt_count;
    return nidx;
  }

  void reset(const RLState& root_state, int expected_sims = 256) {
    nodes.clear();
    edges.clear();
    size_t n_res = static_cast<size_t>(std::max(128, expected_sims + 16));
    nodes.reserve(n_res);
    edges.reserve(n_res * 10);
    root_edge_map.fill(-1);
    size_t tt_cap = 512;
    while (tt_cap < n_res * 2) tt_cap <<= 1;
    tt.assign(tt_cap, TTEntry{});
    tt_count = 0;
    bool dummy_hit = false;
    find_or_create_node(root_state, dummy_hit);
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

  auto eval_cached = [&](const float og[kGlobalDim],
                         const float oc[kNumCardSlots * kCardFeatDim],
                         const uint8_t mask[kNumActions],
                         float out_probs[kNumActions],
                         float out_win_rel[kMaxSeats],
                         PZ02Model::Workspace& ws) {
    NNCacheKey key = compute_obs_cache_key(og, oc, mask);
    if (model.nn_cache.lookup(key, out_probs, out_win_rel)) {
      model.stat_cache_hits.fetch_add(1, std::memory_order_relaxed);
      return;
    }
    float tmp_logits[kNumActions];
    model.forward_with_ws(og, oc, mask, tmp_logits, out_win_rel, ws);
    masked_softmax(tmp_logits, mask, out_probs);
    model.nn_cache.insert(key, out_probs, out_win_rel);
    model.stat_nn_evals.fetch_add(1, std::memory_order_relaxed);
  };

  float obs_g[kGlobalDim];
  float obs_c[kNumCardSlots * kCardFeatDim];
  float root_priors[kNumActions];
  float root_win_rel[kMaxSeats];

  encode_obs(rs0, root_viewer, obs_g, obs_c);
  eval_cached(obs_g, obs_c, root_mask, root_priors, root_win_rel, model.default_ws);
  if (out_root_win_probs_rel) {
    std::memcpy(out_root_win_probs_rel, root_win_rel, sizeof(root_win_rel));
  }

  if (num_legal == 1) {
    for (int a = 0; a < kNumActions; ++a) {
      if (root_mask[a]) return a;
    }
  }

  if (num_sims <= 0) {
    int best_a = -1;
    float best_p = -1.0f;
    for (int a = 0; a < kNumActions; ++a) {
      if (root_mask[a] && root_priors[a] > best_p) {
        best_p = root_priors[a];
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

  int expected_per_world = std::max(64, (num_sims + D - 1) / D);
  for (int w = 0; w < D; ++w) {
    worlds[w].reset(world_states[w], expected_per_world);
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

  // Split total sim budget evenly across D worlds (sum strictly equals num_sims).
  std::vector<int> world_quota(D, 0);
  std::vector<int> world_done(D, 0);
  for (int w = 0; w < D; ++w) {
    world_quota[w] = num_sims / D + (w < (num_sims % D) ? 1 : 0);
  }

  // Round-based coordinator dispatch: each world runs up to kRoundBatch independent exact-PUCT
  // sims per round in parallel across worker threads (100% deterministic, zero worker-to-worker
  // barriers!), with exact mathematical root early stopping between rounds.
  constexpr int kRoundBatch = 32;
  int total_done = 0;
  std::vector<uint64_t> world_dag_hits(D, 0);

  while (total_done < num_sims) {
    // Aggregate global root visits on coordinator thread for exact mathematical early stopping.
    if (total_done >= std::min(128, num_sims / 2)) {
      int32_t top1_n = -1, top2_n = 0;
      for (int a = 0; a < kNumActions; ++a) {
        if (!root_mask[a]) continue;
        int32_t na = 0;
        for (int wi = 0; wi < D; ++wi) {
          int32_t eidx = worlds[wi].root_edge_map[a];
          if (eidx >= 0) na += worlds[wi].edges[eidx].visits;
        }
        if (na > top1_n) {
          top2_n = top1_n;
          top1_n = na;
        } else if (na > top2_n) {
          top2_n = na;
        }
      }
      int remaining = num_sims - total_done;
      if (top1_n > top2_n + remaining) {
        model.stat_early_stops.fetch_add(1, std::memory_order_relaxed);
        break;
      }
    }

    std::vector<int> round_sims(D, 0);
    int round_total = 0;
    for (int w = 0; w < D; ++w) {
      int rem_w = world_quota[w] - world_done[w];
      int step_w = std::min(rem_w, kRoundBatch);
      round_sims[w] = step_w;
      round_total += step_w;
    }
    if (round_total <= 0) break;

    auto run_world_batch = [&](int w, int tid) {
      const int batch_n = round_sims[w];
      if (batch_n <= 0) return;

      WorldTree& wt = worlds[w];
      PZ02Model::Workspace& ws = model.thread_ws[static_cast<size_t>(tid)];
      std::vector<PathStep> path;
      path.reserve(64);
      float local_og[kGlobalDim];
      float local_oc[kNumCardSlots * kCardFeatDim];
      uint8_t leaf_mask[kNumActions];
      float leaf_probs[kNumActions];
      float leaf_win_rel[kMaxSeats];
      float leaf_v_abs[kMaxSeats];

      uint64_t dag_hits_batch = 0;
      for (int s = 0; s < batch_n; ++s) {
        const TreeNode& root_node = wt.nodes[0];
        float sqrt_tot = std::sqrt(static_cast<float>(std::max(1, root_node.total_visits)));
        float visited_prior = 0.0f;
        for (int i = 0; i < root_node.num_children; ++i) {
          const TreeEdge& e = wt.edges[root_node.first_child + i];
          if (e.visits > 0) visited_prior += e.prior;
        }
        float fpu_root = root_v_abs[root_viewer] - eff_root_fpu * std::sqrt(visited_prior);
        float best_sc = -std::numeric_limits<float>::infinity();
        int32_t root_eidx = root_node.first_child;
        for (int i = 0; i < root_node.num_children; ++i) {
          int32_t eidx = root_node.first_child + i;
          const TreeEdge& e = wt.edges[eidx];
          float q = (e.visits > 0) ? (e.win_sum[root_viewer] / static_cast<float>(e.visits)) : fpu_root;
          float u = eff_c_puct * e.prior * sqrt_tot / (1.0f + static_cast<float>(e.visits));
          float sc = q + u;
          if (sc > best_sc) {
            best_sc = sc;
            root_eidx = eidx;
          }
        }
        int root_act = wt.edges[root_eidx].action;

        path.clear();
        path.push_back({0, root_eidx});
        int32_t cur_node = wt.edges[root_eidx].child_node;
        if (cur_node < 0) {
          RLState next_rs = apply_rl_action(wt.nodes[0].state, root_act);
          bool dag_hit = false;
          cur_node = wt.find_or_create_node(next_rs, dag_hit);
          if (dag_hit) ++dag_hits_batch;
          wt.edges[root_eidx].child_node = cur_node;
        }

        int depth = 1;
        bool backed_up = false;
        float backup_v[kMaxSeats] = {0.0f, 0.0f, 0.0f, 0.0f};
        while (!wt.nodes[cur_node].is_terminal && wt.nodes[cur_node].expanded && depth < 64) {
          const TreeNode& n = wt.nodes[cur_node];
          if (n.num_children == 0) {
            RLState passed = n.state;
            apply_rl_pass_in_place(passed);
            if (passed.gs.is_game_over) {
              terminal_win_shares(passed.gs, backup_v);
            } else {
              std::memcpy(backup_v, n.node_v_abs, sizeof(backup_v));
            }
            backup_path(wt, path, backup_v);
            backed_up = true;
            break;
          }
          int32_t eidx = select_internal_child(wt, cur_node);
          path.push_back({cur_node, eidx});
          int32_t next_node = wt.edges[eidx].child_node;
          if (next_node < 0) {
            RLState next_rs = apply_rl_action(wt.nodes[cur_node].state, wt.edges[eidx].action);
            bool dag_hit = false;
            next_node = wt.find_or_create_node(next_rs, dag_hit);
            if (dag_hit) ++dag_hits_batch;
            wt.edges[eidx].child_node = next_node;
          }
          cur_node = next_node;
          ++depth;
        }

        if (!backed_up) {
          TreeNode& leaf = wt.nodes[cur_node];
          if (leaf.is_terminal) {
            std::memcpy(backup_v, leaf.terminal_val_abs, sizeof(backup_v));
            backup_path(wt, path, backup_v);
          } else {
            int nl = legal_rl_mask(leaf.state, leaf_mask);
            if (nl == 0) {
              RLState passed = leaf.state;
              apply_rl_pass_in_place(passed);
              if (passed.gs.is_game_over) {
                terminal_win_shares(passed.gs, backup_v);
              } else {
                encode_obs(leaf.state, leaf.player, local_og, local_oc);
                eval_cached(local_og, local_oc, leaf_mask, leaf_probs, leaf_win_rel, ws);
                rotate_rel_to_abs(leaf_win_rel, leaf.player, num_players, backup_v);
              }
              leaf.expanded = true;
              leaf.num_children = 0;
              std::memcpy(leaf.node_v_abs, backup_v, sizeof(backup_v));
              backup_path(wt, path, backup_v);
            } else {
              encode_obs(leaf.state, leaf.player, local_og, local_oc);
              eval_cached(local_og, local_oc, leaf_mask, leaf_probs, leaf_win_rel, ws);
              rotate_rel_to_abs(leaf_win_rel, leaf.player, num_players, leaf_v_abs);
              expand_node(wt, cur_node, leaf_mask, leaf_probs, leaf_v_abs, false);
              std::memcpy(backup_v, leaf_v_abs, sizeof(backup_v));
              backup_path(wt, path, backup_v);
            }
          }
        }
      }
      world_dag_hits[w] += dag_hits_batch;
    };

    model.pool->parallel_for(D, run_world_batch);

    for (int w = 0; w < D; ++w) {
      world_done[w] += round_sims[w];
    }
    total_done += round_total;
  }

  uint64_t total_dag = 0;
  for (int w = 0; w < D; ++w) total_dag += world_dag_hits[w];
  if (total_dag > 0) {
    model.stat_dag_hits.fetch_add(total_dag, std::memory_order_relaxed);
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
  int sims = std::clamp(static_cast<int>(total_sims), 0, 16384);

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
      // Each discard step picks 1 of at most 6 colors; cap per-step sims so 2-3 token discards stay snappy.
      int step_sims = std::min(sims, 512);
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

PZ_EXPORT int32_t pz_mobile_get_stats(void* handle, uint64_t* out_stats4) {
  if (!handle || !out_stats4) return -1;
  auto* model = static_cast<pokezero_mobile::PZ02Model*>(handle);
  out_stats4[0] = model->stat_nn_evals.load(std::memory_order_relaxed);
  out_stats4[1] = model->stat_cache_hits.load(std::memory_order_relaxed);
  out_stats4[2] = model->stat_dag_hits.load(std::memory_order_relaxed);
  out_stats4[3] = model->stat_early_stops.load(std::memory_order_relaxed);
  return 0;
}

PZ_EXPORT int32_t pz_mobile_clear_cache(void* handle) {
  if (!handle) return -1;
  auto* model = static_cast<pokezero_mobile::PZ02Model*>(handle);
  model->clear_cache_and_stats();
  return 0;
}

}  // extern "C"
