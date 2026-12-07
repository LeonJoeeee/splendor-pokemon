// High-throughput C++17 Multi-World Gumbel-AlphaZero MCTS + Vectorized Self-Play & Eval Pool.
// Compiled into shared library (libpokezero.so) via:
//   g++ -std=c++17 -O3 -march=native -fopenmp -shared -fPIC train/cpp/mcts_lib.cpp -o train/cpp/libpokezero.so
//
// Design highlights:
// - Strictly fair information-set search: every root search creates D independent
//   determinized worlds via redact_rl_for_player() from public state + own hand only.
// - Multi-world Gumbel Sequential Halving (Danihelka et al., ICLR 2022) with exact
//   completedQ improved policy target and perspective-safe multi-step turn backup.
// - Synchronous batched step_collect / step_apply loop: zero locks/deadlocks, OpenMP
//   parallel across all CPU cores, feeds fat batches (256..1024) to Colab H100 GPU.
// - Includes fast C++ Legacy1Ply & ISMC-320 sparring agents for live training telemetry.
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <limits>
#include <numeric>
#include <vector>

#ifdef _OPENMP
#include <omp.h>
#endif

#include "action_map.hpp"
#include "engine.hpp"
#include "features.hpp"

namespace pokezero {

namespace {

constexpr float kGumbelCVisit = 50.0f;
constexpr float kGumbelCScale = 0.1f;
constexpr float kInternalCPuct = 0.75f;  // calibrated for win-share q in [0, 1] (equiv to 1.5 on [-1, 1])
constexpr int kMaxGameRLSteps = 600;

struct SplitMix64 {
  uint64_t x;
  explicit SplitMix64(uint64_t seed) : x(seed) {}
  uint64_t next_u64() {
    uint64_t z = (x += 0x9e3779b97f4a7c15ULL);
    z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9ULL;
    z = (z ^ (z >> 27)) * 0x94d049bb133111ebULL;
    return z ^ (z >> 31);
  }
  uint32_t next_u32() { return static_cast<uint32_t>(next_u64() >> 32); }
  double next_double() { return static_cast<double>(next_u64() >> 11) * (1.0 / 9007199254740992.0); }
  float next_gumbel() {
    double u = next_double();
    if (u < 1e-7) u = 1e-7;
    if (u > 1.0 - 1e-7) u = 1.0 - 1e-7;
    return static_cast<float>(-std::log(-std::log(u)));
  }
};

// Exact N-player terminal win-share vector in ABSOLUTE seat coordinates [0..N-1].
// Sole winner gets 1.0, k-way tie splits 1.0 / k; inactive seats (p >= N) stay 0.0.
inline void terminal_win_shares(const GameState& gs, float out_abs[kMaxSeats]) {
  for (int i = 0; i < kMaxSeats; ++i) out_abs[i] = 0.0f;
  int ws[kMaxPlayers];
  int nw = game_winners(gs, ws);
  if (nw <= 0) return;
  float share = 1.0f / static_cast<float>(nw);
  for (int i = 0; i < nw; ++i) {
    if (ws[i] >= 0 && ws[i] < kMaxSeats) out_abs[ws[i]] = share;
  }
}

// Safely rotate relative-seat win probs p_rel[0..N-1] to absolute seats [0..N-1].
// Strictly loops 0 <= r < num_players after zero-init so inactive slots never overwrite active seats!
inline void rotate_rel_to_abs(const float p_rel[kMaxSeats], int viewer, int num_players,
                              float out_abs[kMaxSeats]) {
  for (int i = 0; i < kMaxSeats; ++i) out_abs[i] = 0.0f;
  for (int r = 0; r < num_players; ++r) {
    out_abs[(viewer + r) % num_players] = p_rel[r];
  }
}

inline void fill_terminal_targets(
    const GameState& gs,
    int viewer_idx,
    float out_win_rel[kMaxSeats],
    float out_sd_rel[kMaxSeats]) {
  const int N = static_cast<int>(gs.num_players);
  float abs_win[kMaxSeats];
  terminal_win_shares(gs, abs_win);
  for (int r = 0; r < kMaxSeats; ++r) {
    out_win_rel[r] = 0.0f;
    out_sd_rel[r] = 0.0f;
  }
  for (int r = 0; r < N; ++r) {
    int ap = (viewer_idx + r) % N;
    out_win_rel[r] = abs_win[ap];
    int max_other = 0;
    for (int o = 0; o < N; ++o) {
      if (o != ap && gs.players[o].points > max_other) max_other = gs.players[o].points;
    }
    out_sd_rel[r] = static_cast<float>(gs.players[ap].points - max_other) / 18.0f;
  }
}

inline int pick_slot_num_players(int slot_idx, int player_mix_mode) {
  if (player_mix_mode >= 2 && player_mix_mode <= 4) return player_mix_mode;
  // Default mixed curriculum (mode 0): 25% 2P, 25% 3P, 50% 4P
  int rem = slot_idx % 4;
  if (rem == 0) return 2;
  if (rem == 1) return 3;
  return 4;
}

inline bool is_game_stalemate(const GameState& gs) {
  for (int i = 0; i < gs.num_players; ++i) {
    if (gs.players[i].points >= kWinThreshold) return false;
  }
  return true;
}

struct TreeNode {
  RLState state;
  uint8_t player = 0;
  bool expanded = false;
  bool is_terminal = false;
  float terminal_val_abs[kMaxSeats] = {};
  float node_v_abs[kMaxSeats] = {};
  uint8_t num_children = 0;
  int32_t first_child = -1;  // indices [first_child .. first_child + num_children) in edge array
  int32_t total_visits = 0;
};

struct TreeEdge {
  uint8_t action = 0;
  int32_t child_node = -1;
  float prior = 0.0f;
  int32_t visits = 0;
  float win_sum[kMaxSeats] = {};  // accumulated absolute-seat win shares in [0, visits]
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
    if (pa.reserved_len > 0 && std::memcmp(pa.reserved, pb.reserved, pa.reserved_len) != 0) return false;
    if (pa.purchased_len > 0 && std::memcmp(pa.purchased, pb.purchased, pa.purchased_len) != 0) return false;
    if (pa.evolved_len > 0 && std::memcmp(pa.evolved, pb.evolved, pa.evolved_len) != 0) return false;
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

  int32_t find_or_create_node(const RLState& next_rs) {
    uint64_t h = hash_rl_state_in_world(next_rs);
    const size_t mask = tt.size() - 1;
    size_t idx = static_cast<size_t>(h) & mask;
    while (tt[idx].node_idx >= 0) {
      if (tt[idx].hash == h && rl_state_equal_in_world(nodes[tt[idx].node_idx].state, next_rs)) {
        return tt[idx].node_idx;
      }
      idx = (idx + 1) & mask;
    }
    TreeNode child{};
    child.state = next_rs;
    child.player = next_rs.gs.current_player;
    child.is_terminal = next_rs.gs.is_game_over;
    if (child.is_terminal) {
      terminal_win_shares(next_rs.gs, child.terminal_val_abs);
    }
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

  void reset(const RLState& root_state, int expected_sims = 128) {
    nodes.clear();
    edges.clear();
    size_t n_res = static_cast<size_t>(std::max(64, expected_sims + 16));
    nodes.reserve(n_res);
    edges.reserve(n_res * 10);
    size_t tt_cap = 256;
    while (tt_cap < n_res * 2) tt_cap <<= 1;
    tt.assign(tt_cap, TTEntry{});
    tt_count = 0;
    find_or_create_node(root_state);
  }
};

struct PathStep {
  int32_t node_idx;
  int32_t edge_idx;
};

// Multi-World MaxN Gumbel Sequential Halving (training) / CRN Root-Pooled MaxN-PUCT (eval).
struct MultiWorldSearch {
  bool active = false;
  bool awaiting_root_eval = false;
  bool awaiting_leaf_eval = false;
  bool finished = false;
  bool add_gumbel = true;
  bool is_full_search = true;

  RLState root_state;
  int root_viewer = 0;
  int num_players = 2;
  uint8_t root_mask[kNumActions] = {};
  int num_legal = 0;

  int num_worlds = 2;
  int max_considered = 4;
  int total_sims = 32;
  int sims_per_world = 16;

  float root_logits[kNumActions] = {};
  float root_priors[kNumActions] = {};
  float root_gumbel[kNumActions] = {};
  float root_v_abs[kMaxSeats] = {};
  float improved_policy[kNumActions] = {};
  int chosen_action = -1;

  // Saved root fair observation so training sample uses exact root public view!
  float root_obs_global[kGlobalDim] = {};
  float root_obs_cards[kNumCardSlots * kCardFeatDim] = {};

  std::vector<WorldTree> worlds;
  // Map root action id -> edge index in world[w].nodes[0]
  std::vector<std::array<int32_t, kNumActions>> root_edge_map;

  // Sequential halving state (used when add_gumbel == true)
  std::vector<int> candidates;
  int total_phases = 0;
  int cur_phase = 0;
  int sims_done_in_world = 0;
  int phase_visits_per_cand = 0;
  int cur_cand_pos = 0;
  int cur_cand_visit = 0;
  int cur_world = 0;

  // Root-pooled multi-world PUCT state (used at eval time when add_gumbel == false)
  int eval_sims_done = 0;

  // Pending leaf expansion state
  int pending_world = 0;
  int pending_leaf_node = -1;
  uint8_t pending_leaf_mask[kNumActions] = {};
  std::vector<PathStep> pending_path;

  void start(
      const RLState& rs,
      int D,
      int m,
      int budget_sims,
      bool gumbel_noise,
      bool full_flag,
      uint64_t seed) {
    active = true;
    finished = false;
    awaiting_root_eval = false;
    awaiting_leaf_eval = false;
    add_gumbel = gumbel_noise;
    is_full_search = full_flag;
    root_state = rs;
    root_viewer = rs.gs.current_player;
    num_players = static_cast<int>(rs.gs.num_players);
    num_legal = legal_rl_mask(rs, root_mask);
    chosen_action = -1;
    std::memset(improved_policy, 0, sizeof(improved_policy));

    encode_obs(rs, root_viewer, root_obs_global, root_obs_cards);

    if (num_legal == 0) {
      chosen_action = -1;
      finished = true;
      return;
    }

    // Fast path: forced single legal move (still needs no search; policy is 1-hot)
    if (num_legal == 1) {
      for (int a = 0; a < kNumActions; ++a) {
        if (root_mask[a]) {
          chosen_action = a;
          improved_policy[a] = 1.0f;
          break;
        }
      }
      finished = true;
      return;
    }

    num_worlds = std::max(1, D);
    max_considered = std::max(2, std::min(m, num_legal));
    total_sims = std::max(0, budget_sims);
    sims_per_world = (total_sims > 0) ? std::max(1, total_sims / num_worlds) : 0;

    SplitMix64 rng(seed);
    for (int a = 0; a < kNumActions; ++a) {
      root_gumbel[a] = (add_gumbel && root_mask[a]) ? rng.next_gumbel() : 0.0f;
    }

    worlds.resize(num_worlds);
    root_edge_map.resize(num_worlds);
    if (total_sims > 0) {
      for (int w = 0; w < num_worlds; ++w) {
        uint32_t dseed = rng.next_u32();
        RLState det = redact_rl_for_player(rs, root_viewer, dseed);
        worlds[w].reset(det, sims_per_world);
        root_edge_map[w].fill(-1);
      }
    }
    awaiting_root_eval = true;
  }

  void fill_pending_obs(float* out_g, float* out_c, uint8_t* out_m) const {
    if (awaiting_root_eval) {
      std::memcpy(out_g, root_obs_global, sizeof(float) * kGlobalDim);
      std::memcpy(out_c, root_obs_cards, sizeof(float) * kNumCardSlots * kCardFeatDim);
      std::memcpy(out_m, root_mask, sizeof(uint8_t) * kNumActions);
    } else if (awaiting_leaf_eval) {
      const TreeNode& leaf = worlds[pending_world].nodes[pending_leaf_node];
      encode_obs(leaf.state, leaf.player, out_g, out_c);
      std::memcpy(out_m, pending_leaf_mask, sizeof(uint8_t) * kNumActions);
    }
  }

  static void masked_softmax(const float raw_logits[kNumActions],
                             const uint8_t mask[kNumActions],
                             float out_centered[kNumActions],
                             float out_probs[kNumActions]) {
    float max_l = -std::numeric_limits<float>::infinity();
    for (int a = 0; a < kNumActions; ++a) {
      if (mask[a] && raw_logits[a] > max_l) max_l = raw_logits[a];
    }
    double sum_exp = 0.0;
    for (int a = 0; a < kNumActions; ++a) {
      if (mask[a]) {
        float c = raw_logits[a] - max_l;
        out_centered[a] = c;
        double e = std::exp(static_cast<double>(c));
        out_probs[a] = static_cast<float>(e);
        sum_exp += e;
      } else {
        out_centered[a] = -1e9f;
        out_probs[a] = 0.0f;
      }
    }
    float inv = (sum_exp > 0.0) ? static_cast<float>(1.0 / sum_exp) : 0.0f;
    for (int a = 0; a < kNumActions; ++a) out_probs[a] *= inv;
  }

  void expand_node(WorldTree& wt, int32_t node_idx, const uint8_t mask[kNumActions],
                   const float probs[kNumActions], const float v_abs[kMaxSeats], bool is_root, int world_idx) {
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
      if (is_root) root_edge_map[world_idx][a] = eidx;
      ++cnt;
    }
    n.num_children = cnt;
  }

  void backup_path(WorldTree& wt, const std::vector<PathStep>& path, const float val_abs[kMaxSeats]) {
    for (int i = static_cast<int>(path.size()) - 1; i >= 0; --i) {
      TreeNode& parent = wt.nodes[path[i].node_idx];
      TreeEdge& edge = wt.edges[path[i].edge_idx];
      edge.visits += 1;
      for (int p = 0; p < num_players; ++p) {
        edge.win_sum[p] += val_abs[p];
      }
      parent.total_visits += 1;
    }
  }

  void compute_root_stats(int a, int32_t& out_visits, float& out_q01) const {
    int32_t tot_n = 0;
    float tot_w = 0.0f;
    for (int w = 0; w < num_worlds; ++w) {
      int32_t eidx = root_edge_map[w][a];
      if (eidx >= 0) {
        tot_n += worlds[w].edges[eidx].visits;
        tot_w += worlds[w].edges[eidx].win_sum[root_viewer];
      }
    }
    out_visits = tot_n;
    if (tot_n > 0) {
      out_q01 = tot_w / static_cast<float>(tot_n);  // already in [0, 1]
    } else {
      out_q01 = root_v_abs[root_viewer];
    }
  }

  float sigma_transform(float q01, int32_t max_visits) const {
    float avg_max_n = static_cast<float>(max_visits) / static_cast<float>(std::max(1, num_worlds));
    // Scale Q spread by N / 2 so 3P (1.5x) and 4P (2.0x) preserve 2P-equivalent Gumbel policy
    // improvement signal against fixed-variance Gumbel noise (exact 1.0x identity for 2P).
    float np_inv_scale = static_cast<float>(num_players) * 0.5f;
    return (kGumbelCVisit + avg_max_n) * kGumbelCScale * np_inv_scale * q01;
  }

  void setup_phase() {
    int k = static_cast<int>(candidates.size());
    int rem_phases = total_phases - cur_phase;
    int rem_sims_per_world = std::max(0, sims_per_world - sims_done_in_world);
    if (rem_phases <= 1 || k <= 2) {
      phase_visits_per_cand = std::max(1, rem_sims_per_world / std::max(1, k));
    } else {
      int extra = rem_sims_per_world / (rem_phases * k);
      phase_visits_per_cand = std::max(1, extra);
    }
    cur_cand_pos = 0;
    cur_cand_visit = 0;
    cur_world = 0;
  }

  void finalize_search() {
    if (total_sims == 0) {
      // 0-sim raw policy argmax (or Gumbel-perturbed argmax if add_gumbel)
      int best_a = -1;
      float best_s = -std::numeric_limits<float>::infinity();
      for (int a = 0; a < kNumActions; ++a) {
        if (!root_mask[a]) continue;
        float s = root_gumbel[a] + root_logits[a];
        if (s > best_s) {
          best_s = s;
          best_a = a;
        }
      }
      chosen_action = best_a;
      std::memcpy(improved_policy, root_priors, sizeof(improved_policy));
      finished = true;
      return;
    }

    int32_t visits[kNumActions] = {};
    float q01[kNumActions] = {};
    int32_t max_n = 0;
    int32_t sum_n = 0;
    float sum_pi_visited = 0.0f;
    float sum_pi_q = 0.0f;

    for (int a = 0; a < kNumActions; ++a) {
      if (!root_mask[a]) continue;
      compute_root_stats(a, visits[a], q01[a]);
      if (visits[a] > max_n) max_n = visits[a];
      sum_n += visits[a];
      if (visits[a] > 0) {
        sum_pi_visited += root_priors[a];
        sum_pi_q += root_priors[a] * q01[a];
      }
    }

    // Eval-time deterministic Multi-World Root-Pooled PUCT finalization:
    // choose most-visited root action across all worlds (tie-break by pooled Q, then prior).
    if (!add_gumbel) {
      int best_a = -1;
      int32_t best_n = -1;
      float best_q = -1e9f;
      float best_p = -1e9f;
      float inv_sum = (sum_n > 0) ? (1.0f / static_cast<float>(sum_n)) : 0.0f;
      for (int a = 0; a < kNumActions; ++a) {
        if (!root_mask[a]) {
          improved_policy[a] = 0.0f;
          continue;
        }
        improved_policy[a] = (sum_n > 0) ? (static_cast<float>(visits[a]) * inv_sum) : root_priors[a];
        if (visits[a] > best_n ||
            (visits[a] == best_n && q01[a] > best_q + 1e-6f) ||
            (visits[a] == best_n && std::fabs(q01[a] - best_q) <= 1e-6f && root_priors[a] > best_p)) {
          best_n = visits[a];
          best_q = q01[a];
          best_p = root_priors[a];
          best_a = a;
        }
      }
      chosen_action = best_a;
      finished = true;
      return;
    }

    float root_v01 = root_v_abs[root_viewer];
    float v_mix = root_v01;
    if (sum_n > 0 && sum_pi_visited > 1e-8f) {
      v_mix = (root_v01 + (static_cast<float>(sum_n) / sum_pi_visited) * sum_pi_q) /
              (1.0f + static_cast<float>(sum_n));
    }

    // Improved policy target via completedQ (Danihelka et al., Eq. 11)
    float imp_logits[kNumActions];
    for (int a = 0; a < kNumActions; ++a) {
      if (!root_mask[a]) {
        imp_logits[a] = -1e9f;
        continue;
      }
      float cq = (visits[a] > 0) ? q01[a] : v_mix;
      imp_logits[a] = root_logits[a] + sigma_transform(cq, max_n);
    }
    float dummy_c[kNumActions];
    masked_softmax(imp_logits, root_mask, dummy_c, improved_policy);

    // Choose best survivor by g(a) + logits(a) + sigma(q01(a))
    int best_a = candidates.front();
    float best_s = -std::numeric_limits<float>::infinity();
    for (int a : candidates) {
      float s = root_gumbel[a] + root_logits[a] + sigma_transform(q01[a], max_n);
      if (s > best_s) {
        best_s = s;
        best_a = a;
      }
    }
    chosen_action = best_a;
    finished = true;
  }

  void advance_simulation_schedule() {
    while (!finished && !awaiting_leaf_eval) {
      int w = 0;
      int root_act = -1;

      if (!add_gumbel) {
        // Evaluation mode: Multi-World Root-Pooled PUCT (zero hard-pruning, zero Strategy Fusion at root)
        if (eval_sims_done >= total_sims) {
          finalize_search();
          return;
        }
        int32_t tot_n = eval_sims_done;
        float sqrt_tot = std::sqrt(static_cast<float>(std::max(1, tot_n)));
        int32_t vis[kNumActions] = {};
        float q_val[kNumActions] = {};
        float visited_prior = 0.0f;
        for (int a = 0; a < kNumActions; ++a) {
          if (!root_mask[a]) continue;
          int32_t na = 0;
          float wa = 0.0f;
          for (int wi = 0; wi < num_worlds; ++wi) {
            int32_t eidx = root_edge_map[wi][a];
            if (eidx >= 0) {
              na += worlds[wi].edges[eidx].visits;
              wa += worlds[wi].edges[eidx].win_sum[root_viewer];
            }
          }
          vis[a] = na;
          if (na > 0) {
            q_val[a] = wa / static_cast<float>(na);  // in [0, 1]
            visited_prior += root_priors[a];
          }
        }
        // Scale PUCT exploration & FPU reduction by 2 / N to match N-player win-share Q spread
        // (1.0x for 2P, 0.667x for 3P, 0.50x for 4P).
        float np_scale = 2.0f / static_cast<float>(num_players);
        float fpu_root = root_v_abs[root_viewer] - (0.10f * np_scale) * std::sqrt(visited_prior);
        float best_sc = -std::numeric_limits<float>::infinity();
        for (int a = 0; a < kNumActions; ++a) {
          if (!root_mask[a]) continue;
          float q = (vis[a] > 0) ? q_val[a] : fpu_root;
          float u = (kInternalCPuct * np_scale) * root_priors[a] * sqrt_tot / (1.0f + static_cast<float>(vis[a]));
          float sc = q + u;
          if (sc > best_sc) {
            best_sc = sc;
            root_act = a;
          }
        }
        // Per-action round-robin across worlds guarantees Common Random Numbers parity:
        // every root candidate visits worlds 0, 1, ..., D-1 in lockstep without world aliasing!
        w = vis[root_act] % num_worlds;
        ++eval_sims_done;
      } else {
        // Training mode: Gumbel Sequential Halving
        if (cur_cand_pos >= static_cast<int>(candidates.size())) {
          sims_done_in_world += phase_visits_per_cand * static_cast<int>(candidates.size());

          // Rank current candidates by g + logits + sigma(q01) and halve!
          int32_t max_n = 0;
          int32_t vis[kNumActions] = {};
          float q01[kNumActions] = {};
          for (int a : candidates) {
            compute_root_stats(a, vis[a], q01[a]);
            if (vis[a] > max_n) max_n = vis[a];
          }
          std::sort(candidates.begin(), candidates.end(), [&](int a, int b) {
            float sa = root_gumbel[a] + root_logits[a] + sigma_transform(q01[a], max_n);
            float sb = root_gumbel[b] + root_logits[b] + sigma_transform(q01[b], max_n);
            return sa > sb;
          });

          int next_k = static_cast<int>(candidates.size() + 1) / 2;
          if (next_k >= static_cast<int>(candidates.size())) next_k = 1;
          candidates.resize(next_k);
          ++cur_phase;

          if (candidates.size() <= 1 || cur_phase >= total_phases || sims_done_in_world >= sims_per_world) {
            finalize_search();
            return;
          }
          setup_phase();
        }

        // Run one simulation for (cur_world, candidates[cur_cand_pos])
        w = cur_world;
        root_act = candidates[cur_cand_pos];

        // Advance indices for next simulation right away
        ++cur_world;
        if (cur_world >= num_worlds) {
          cur_world = 0;
          ++cur_cand_visit;
          if (cur_cand_visit >= phase_visits_per_cand) {
            cur_cand_visit = 0;
            ++cur_cand_pos;
          }
        }
      }

      WorldTree& wt = worlds[w];
      pending_path.clear();

      // Step 0: forced root action `root_act`
      int32_t root_eidx = root_edge_map[w][root_act];
      pending_path.push_back({0, root_eidx});
      int32_t cur_node = wt.edges[root_eidx].child_node;
      if (cur_node < 0) {
        RLState next_rs = apply_rl_action(wt.nodes[0].state, root_act);
        cur_node = wt.find_or_create_node(next_rs);
        wt.edges[root_eidx].child_node = cur_node;
      }

      // Traverse inside tree using MaxN PUCT until unexpanded leaf or terminal node
      int depth = 1;
      while (!wt.nodes[cur_node].is_terminal && wt.nodes[cur_node].expanded && depth < 64) {
        const TreeNode& n = wt.nodes[cur_node];
        if (n.num_children == 0) {
          // Rare stalemate pass inside simulation
          RLState passed = n.state;
          apply_rl_pass_in_place(passed);
          float tv[kMaxSeats];
          if (passed.gs.is_game_over) {
            terminal_win_shares(passed.gs, tv);
          } else {
            std::memcpy(tv, n.node_v_abs, sizeof(tv));
          }
          backup_path(wt, pending_path, tv);
          cur_node = -1;
          break;
        }
        float visited_prior = 0.0f;
        for (int i = 0; i < n.num_children; ++i) {
          const TreeEdge& e = wt.edges[n.first_child + i];
          if (e.visits > 0) visited_prior += e.prior;
        }
        float np_scale_i = 2.0f / static_cast<float>(num_players);
        float fpu = n.node_v_abs[n.player] - (0.15f * np_scale_i) * std::sqrt(visited_prior);
        float sqrt_n = std::sqrt(static_cast<float>(std::max(1, n.total_visits)));
        int32_t best_e = n.first_child;
        float best_score = -std::numeric_limits<float>::infinity();
        for (int i = 0; i < n.num_children; ++i) {
          int32_t eidx = n.first_child + i;
          const TreeEdge& e = wt.edges[eidx];
          float q = (e.visits > 0) ? (e.win_sum[n.player] / static_cast<float>(e.visits)) : fpu;
          float u = (kInternalCPuct * np_scale_i) * e.prior * sqrt_n / (1.0f + static_cast<float>(e.visits));
          float sc = q + u;
          if (sc > best_score) {
            best_score = sc;
            best_e = eidx;
          }
        }
        pending_path.push_back({cur_node, best_e});
        int32_t next_node = wt.edges[best_e].child_node;
        if (next_node < 0) {
          RLState next_rs = apply_rl_action(wt.nodes[cur_node].state, wt.edges[best_e].action);
          next_node = wt.find_or_create_node(next_rs);
          wt.edges[best_e].child_node = next_node;
        }
        cur_node = next_node;
        ++depth;
      }

      if (cur_node < 0) continue;

      TreeNode& leaf = wt.nodes[cur_node];
      if (leaf.is_terminal) {
        backup_path(wt, pending_path, leaf.terminal_val_abs);
        continue;
      }
      if (leaf.expanded) {
        backup_path(wt, pending_path, leaf.node_v_abs);
        continue;
      }

      // Check legal moves at leaf; if 0 legal moves -> create/reuse pass-turn node (never mutate TT node!)
      int leaf_legal = legal_rl_mask(leaf.state, pending_leaf_mask);
      if (leaf_legal == 0) {
        RLState passed = leaf.state;
        apply_rl_pass_in_place(passed);
        int32_t pass_node = wt.find_or_create_node(passed);
        wt.edges[pending_path.back().edge_idx].child_node = pass_node;
        cur_node = pass_node;
        TreeNode& pleaf = wt.nodes[cur_node];
        if (pleaf.is_terminal) {
          backup_path(wt, pending_path, pleaf.terminal_val_abs);
          continue;
        }
        if (pleaf.expanded) {
          backup_path(wt, pending_path, pleaf.node_v_abs);
          continue;
        }
        leaf_legal = legal_rl_mask(pleaf.state, pending_leaf_mask);
        if (leaf_legal == 0) {
          float eq[kMaxSeats] = {};
          for (int p = 0; p < num_players; ++p) eq[p] = 1.0f / static_cast<float>(num_players);
          backup_path(wt, pending_path, eq);
          continue;
        }
      }

      // Pause this search and request neural GPU evaluation of `leaf`!
      pending_world = w;
      pending_leaf_node = cur_node;
      awaiting_leaf_eval = true;
      return;
    }
  }

  void receive_eval(const float raw_logits[kNumActions], const float rel_win_probs[kMaxSeats]) {
    if (awaiting_root_eval) {
      awaiting_root_eval = false;
      rotate_rel_to_abs(rel_win_probs, root_viewer, num_players, root_v_abs);
      masked_softmax(raw_logits, root_mask, root_logits, root_priors);

      if (total_sims == 0) {
        finalize_search();
        return;
      }

      for (int w = 0; w < num_worlds; ++w) {
        expand_node(worlds[w], 0, root_mask, root_priors, root_v_abs, true, w);
      }

      // Pick top-m legal actions by g(a) + logits(a)
      candidates.clear();
      for (int a = 0; a < kNumActions; ++a) {
        if (root_mask[a]) candidates.push_back(a);
      }
      std::sort(candidates.begin(), candidates.end(), [&](int a, int b) {
        return (root_gumbel[a] + root_logits[a]) > (root_gumbel[b] + root_logits[b]);
      });
      if (static_cast<int>(candidates.size()) > max_considered) {
        candidates.resize(max_considered);
      }

      total_phases = 0;
      for (int k = static_cast<int>(candidates.size()); k > 1; k = (k + 1) / 2) {
        ++total_phases;
      }
      cur_phase = 0;
      sims_done_in_world = 0;
      eval_sims_done = 0;
      setup_phase();
      advance_simulation_schedule();
    } else if (awaiting_leaf_eval) {
      awaiting_leaf_eval = false;
      float centered[kNumActions], probs[kNumActions];
      masked_softmax(raw_logits, pending_leaf_mask, centered, probs);
      WorldTree& wt = worlds[pending_world];
      float leaf_v_abs[kMaxSeats];
      rotate_rel_to_abs(rel_win_probs, wt.nodes[pending_leaf_node].player, num_players, leaf_v_abs);
      expand_node(wt, pending_leaf_node, pending_leaf_mask, probs, leaf_v_abs, false, pending_world);
      backup_path(wt, pending_path, leaf_v_abs);
      advance_simulation_schedule();
    }
  }
};

// ---------------- Training Sample Record ----------------
struct TrainingSample {
  float obs_global[kGlobalDim];
  float obs_cards[kNumCardSlots * kCardFeatDim];
  uint8_t legal_mask[kNumActions];
  float policy_target[kNumActions];
  float policy_weight;          // 1.0 for unforced full-search turns
  float win_target[kMaxSeats];  // relative-seat win share distribution (sums to 1.0 over active seats)
  float score_diff[kMaxSeats];  // relative-seat (pts - max_other_pts) / 18.0f
  float rem_turns;              // remaining turns / 100.0f
};

struct PendingStepRecord {
  float obs_global[kGlobalDim];
  float obs_cards[kNumCardSlots * kCardFeatDim];
  uint8_t legal_mask[kNumActions];
  float policy_target[kNumActions];
  float policy_weight;
  int8_t player_idx;
  uint16_t turn_number;
};

struct GameSlot {
  RLState rs;
  MultiWorldSearch search;
  std::vector<PendingStepRecord> episode;
  SplitMix64 rng{1};
  int rl_steps = 0;
  int num_players = 2;
  uint32_t game_seed = 0;

  void reset_game(int np, uint32_t seed) {
    num_players = np;
    game_seed = seed;
    rs = RLState::from_game(create_game(np, seed, true));
    episode.clear();
    episode.reserve(128);
    rl_steps = 0;
    search.active = false;
    search.finished = false;
  }
};

// ---------------- Fast C++ Sparring Opponents (Legacy1Ply & ISMC-320) ----------------
inline double legacy_eval_state(const GameState& st, int idx, const uint8_t known_mask[kNumCards]) {
  const PlayerState& me = st.players[idx];
  double score = 4.505 * me.points;
  int tot_b = me.bonuses[0] + me.bonuses[1] + me.bonuses[2] + me.bonuses[3] + me.bonuses[4];
  double decay = std::max(0.3, 1.0 - static_cast<double>(me.points) / 18.0);
  score += 1.162 * tot_b * decay;

  double pp = static_cast<double>(me.tokens[5]);
  for (int c = 0; c < 5; ++c) pp += std::min(6, me.tokens[c] + me.bonuses[c]);
  score += 2.015 * pp;

  double afford = 0.0, best_aff = 0.0, tempo = 0.0;
  int my_tok = me.tokens_total();
  auto score_card = [&](int cid) {
    const CardDef& card = kCards[cid];
    if (can_afford(me, cid)) {
      afford += 1.0 + card.points * 0.3;
      if (card.points > best_aff) best_aff = card.points;
    } else if (card.points > 0) {
      int need = card.cost[5];
      for (int c = 0; c < 5; ++c) {
        int d = card.cost[c] - me.bonuses[c];
        if (d > 0) need += d;
      }
      int gap = std::max(0, need - my_tok);
      tempo += card.points * std::max(0.0, 1.0 - gap / 3.0);
    }
  };
  for (int p = 0; p < kNumPiles; ++p) {
    for (int s = 0; s < kPileSlots[p]; ++s) {
      int8_t cid = st.decks[p].face_up[s];
      if (cid >= 0 && known_mask[cid]) score_card(cid);
    }
  }
  for (uint8_t j = 0; j < me.reserved_len; ++j) score_card(me.reserved[j]);

  int evo_r = 0, evo_s = 0;
  for (uint8_t i = 0; i < me.purchased_len; ++i) {
    const CardDef& x = kCards[me.purchased[i]];
    if (x.can_evolve) {
      if (me.meets_evo_cost(x.evo_cost)) ++evo_r;
      else ++evo_s;
    }
  }
  score += 1.028 * afford + 2.302 * evo_r + 0.217 * evo_s +
           0.908 * me.reserved_len + 0.526 * best_aff + 0.329 * tempo;
  int max_any = 0;
  for (int i = 0; i < st.num_players; ++i) {
    if (st.players[i].points > max_any) max_any = st.players[i].points;
  }
  if (max_any >= kWinThreshold - 3) score += 9.315 * me.points;
  return score;
}

inline uint32_t public_decision_seed(const GameState& st) {
  uint32_t h = (static_cast<uint32_t>(st.turn_number) * 0x9E3779B1u) ^
               (static_cast<uint32_t>(st.current_player) * 31u);
  h ^= static_cast<uint32_t>(st.pool_total()) * 17u;
  for (int i = 0; i < st.num_players; ++i) {
    const PlayerState& p = st.players[i];
    h = (h * 31u) ^ static_cast<uint32_t>(p.points) ^
        (static_cast<uint32_t>(p.purchased_len) << 4) ^
        static_cast<uint32_t>(p.tokens_total());
  }
  // Mix strictly public face-up board cards so opening-turn determinizations
  // vary across distinct deals without leaking hidden drawPile order.
  for (int p = 0; p < kNumPiles; ++p) {
    for (int s = 0; s < kPileSlots[p]; ++s) {
      int32_t cid = static_cast<int32_t>(st.decks[p].face_up[s]);
      h = (h * 0x01000193u) ^ static_cast<uint32_t>(cid + 2);
    }
  }
  return h;
}

inline EngineAction choose_cpp_legacy_move(const GameState& auth_st) {
  int idx = auth_st.current_player;
  uint32_t ps = public_decision_seed(auth_st);
  GameState fair = redact_for_player(auth_st, idx, ps ^ 0x5A5A5A5Au);
  auto moves = legal_moves(fair);
  if (moves.empty()) return EngineAction{kActEndTurn};

  uint8_t known[kNumCards];
  std::memset(known, 0, sizeof(known));
  for (int p = 0; p < kNumPiles; ++p) {
    for (int s = 0; s < kPileSlots[p]; ++s) {
      int8_t c = fair.decks[p].face_up[s];
      if (c >= 0) known[c] = 1;
    }
  }

  std::vector<EngineAction> pool;
  if (!fair.awaiting_discard && !fair.awaiting_evolve) {
    for (const auto& m : moves) {
      if (m.type == kActBuyBoard || m.type == kActBuyReserved) pool.push_back(m);
    }
  }
  if (pool.empty()) pool = moves;

  Mulberry32 rng(ps);
  EngineAction best = pool.front();
  double best_sc = -1e18;
  for (const auto& m : pool) {
    GameState ns = apply_action(fair, m);
    double sc = legacy_eval_state(ns, idx, known) + rng.next() * 0.001;
    if (sc > best_sc) {
      best_sc = sc;
      best = m;
    }
  }
  return best;
}

// Fast C++ smart discard + playout + ISMC-320 mirroring app/lib/ai/master_ai.dart for live monitoring!
inline EngineAction cpp_smart_discard(const GameState& st, int idx) {
  const PlayerState& me = st.players[idx];
  int excess = me.tokens_total() - kHandLimit;
  EngineAction da{};
  da.type = kActDiscard;
  if (excess <= 0) return da;

  double demand[5] = {0.05, 0.05, 0.05, 0.05, 0.05};
  for (uint8_t i = 0; i < me.purchased_len; ++i) {
    const CardDef& o = kCards[me.purchased[i]];
    if (!o.can_evolve) continue;
    for (int c = 0; c < 5; ++c) {
      int mb = o.evo_cost[c] - me.bonuses[c];
      if (mb > 0) demand[c] += 1.4 / mb;
    }
  }
  auto add_card = [&](int cid, bool is_res) {
    int d = effective_deficit(me, cid);
    if (d > 4) return;
    const CardDef& cd = kCards[cid];
    double w = (cd.points * 1.5 + cd.bonus_amount + (is_res ? 0.8 : 0.0)) / (d + 1.0);
    for (int c = 0; c < 5; ++c) {
      int need = cd.cost[c] - me.bonuses[c];
      int gap = need - me.tokens[c];
      if (gap > 0) demand[c] += w * (gap <= 2 ? 0.8 : 0.4);
      else if (need > 0) demand[c] += w * 0.65;
    }
  };
  for (int p = 0; p < kNumPiles; ++p) {
    for (int s = 0; s < kPileSlots[p]; ++s) {
      if (st.decks[p].face_up[s] >= 0) add_card(st.decks[p].face_up[s], false);
    }
  }
  for (uint8_t j = 0; j < me.reserved_len; ++j) add_card(me.reserved[j], true);

  for (int step = 0; step < excess; ++step) {
    int worst = 5;
    double low = 1e18;
    for (int c = 0; c < 5; ++c) {
      int rem = me.tokens[c] - da.vals[c];
      if (rem <= 0) continue;
      double keep = demand[c] - (rem > 2 ? (rem - 2) * 0.35 : 0.0);
      if (keep < low) {
        low = keep;
        worst = c;
      }
    }
    da.vals[worst] += 1;
  }
  return da;
}

inline bool cpp_fast_playout_move(const GameState& st, Mulberry32& rng, EngineAction& out_act) {
  int idx = st.current_player;
  const PlayerState& me = st.players[idx];
  if (st.awaiting_discard) {
    out_act = cpp_smart_discard(st, idx);
    return true;
  }
  if (st.awaiting_evolve) {
    std::vector<EngineAction> evos;
    legal_evolutions(st, me, evos);
    if (evos.empty()) {
      out_act = EngineAction{kActEndTurn};
      return true;
    }
    EngineAction best = evos[0];
    int best_g = -999;
    for (const auto& e : evos) {
      int g = (kCards[e.card_idx].points - kCards[e.from_card_idx].points) * 10 +
              kCards[e.card_idx].bonus_amount * 2;
      if (g > best_g) {
        best_g = g;
        best = e;
      }
    }
    out_act = best;
    return true;
  }

  int max_any = 0;
  for (int i = 0; i < st.num_players; ++i) {
    if (st.players[i].points > max_any) max_any = st.players[i].points;
  }
  bool endgame = max_any >= kWinThreshold - 4;
  double decay = std::max(0.22, 1.0 - static_cast<double>(me.points) / 18.0);

  int8_t vis_pts[kNumSpecies];
  std::memset(vis_pts, -1, sizeof(vis_pts));
  for (int p = 0; p < 3; ++p) {
    for (int s = 0; s < kPileSlots[p]; ++s) {
      int8_t c = st.decks[p].face_up[s];
      if (c >= 0 && kCards[c].points > vis_pts[kCards[c].species_idx]) {
        vis_pts[kCards[c].species_idx] = kCards[c].points;
      }
    }
  }
  if (st.evolve_from_reserved) {
    for (uint8_t j = 0; j < me.reserved_len; ++j) {
      int8_t c = me.reserved[j];
      if (kCards[c].kind == kKindNormal && kCards[c].points > vis_pts[kCards[c].species_idx]) {
        vis_pts[kCards[c].species_idx] = kCards[c].points;
      }
    }
  }

  bool has_buy = false;
  EngineAction best_buy{};
  double best_buy_sc = -1e18;
  auto consider_buy = [&](int cid, bool from_res) {
    int8_t pay[6];
    if (!compute_payment(me, cid, pay)) return;
    const CardDef& card = kCards[cid];
    int inst_evo = 0;
    if (card.can_evolve && vis_pts[card.evolves_to_species] >= 0) {
      bool ok = true;
      for (int c = 0; c < 5; ++c) {
        int b = me.bonuses[c] + (card.bonus_color == c ? card.bonus_amount : 0);
        if (b < card.evo_cost[c]) { ok = false; break; }
      }
      if (ok && vis_pts[card.evolves_to_species] - card.points > inst_evo) {
        inst_evo = vis_pts[card.evolves_to_species] - card.points;
      }
    }
    double evo_prog = 0.0;
    for (uint8_t i = 0; i < me.purchased_len; ++i) {
      const CardDef& o = kCards[me.purchased[i]];
      if (!o.can_evolve) continue;
      int gap = o.evo_cost[card.bonus_color] - me.bonuses[card.bonus_color];
      if (gap <= 0) continue;
      int8_t vp = vis_pts[o.evolves_to_species];
      if (gap <= card.bonus_amount) {
        bool all = true;
        for (int c = 0; c < 5; ++c) {
          int b = me.bonuses[c] + (card.bonus_color == c ? card.bonus_amount : 0);
          if (b < o.evo_cost[c]) { all = false; break; }
        }
        if (all && vp >= 0 && card.species_idx != o.evolves_to_species) {
          int gain = vp - o.points;
          if (gain > inst_evo) inst_evo = gain;
        } else if (all) {
          evo_prog += 3.0 * decay;
        }
      } else {
        evo_prog += (vp >= 0 ? 1.8 : 0.9) * card.bonus_amount / gap * decay;
      }
    }
    int tot_pts = card.points + inst_evo;
    int cost_tot = card.cost[0] + card.cost[1] + card.cost[2] + card.cost[3] + card.cost[4] + card.cost[5];
    double sc = tot_pts * (endgame ? 13.0 : 5.4) + card.bonus_amount * 3.0 * decay +
                evo_prog - cost_tot * 0.12 + (card.can_evolve ? 0.65 * decay : 0.0) +
                (from_res ? 0.35 : 0.0) + rng.next() * 0.05;
    if (me.points + tot_pts >= kWinThreshold) sc += 200.0 + tot_pts * 10.0;
    if (sc > best_buy_sc) {
      best_buy_sc = sc;
      has_buy = true;
      best_buy = EngineAction{};
      best_buy.type = from_res ? kActBuyReserved : kActBuyBoard;
      best_buy.card_idx = static_cast<int8_t>(cid);
      std::memcpy(best_buy.vals, pay, 6);
    }
  };

  for (int p = 0; p < kNumPiles; ++p) {
    for (int s = 0; s < kPileSlots[p]; ++s) {
      if (st.decks[p].face_up[s] >= 0) consider_buy(st.decks[p].face_up[s], false);
    }
  }
  for (uint8_t j = 0; j < me.reserved_len; ++j) consider_buy(me.reserved[j], true);
  if (has_buy) {
    out_act = best_buy;
    return true;
  }

  double need[5] = {0.05, 0.05, 0.05, 0.05, 0.05};
  auto score_t = [&](int cid, bool is_res) {
    int miss = effective_deficit(me, cid);
    if (miss <= 0 || miss > 5) return;
    const CardDef& c = kCards[cid];
    double w = (c.points * (endgame ? 3.8 : 1.65) + c.bonus_amount * 1.55 * decay + (is_res ? 0.5 : 0.0)) /
               (miss + 0.45);
    for (int col = 0; col < 5; ++col) {
      int gap = c.cost[col] - me.bonuses[col] - me.tokens[col];
      if (gap > 0) need[col] += w * (gap >= 2 ? 1.28 : 1.0);
    }
  };
  for (int p = 0; p < kNumPiles; ++p) {
    for (int s = 0; s < kPileSlots[p]; ++s) {
      if (st.decks[p].face_up[s] >= 0) score_t(st.decks[p].face_up[s], false);
    }
  }
  for (uint8_t j = 0; j < me.reserved_len; ++j) score_t(me.reserved[j], true);

  int avail[5];
  double noisy[5];
  int na = 0;
  for (int c = 0; c < 5; ++c) {
    if (st.token_pool[c] > 0) {
      avail[na++] = c;
      noisy[c] = need[c] + rng.next() * 0.02;
    }
  }
  for (int i = 1; i < na; ++i) {
    int key = avail[i];
    int j = i - 1;
    while (j >= 0 && noisy[avail[j]] < noisy[key]) {
      avail[j + 1] = avail[j];
      --j;
    }
    avail[j + 1] = key;
  }

  bool has_take = false;
  EngineAction best_take{};
  double best_take_sc = -1.0;
  if (na > 0) {
    int tc = std::min(3, na);
    best_take = EngineAction{};
    best_take.type = kActTakeThree;
    best_take.param = static_cast<int8_t>(tc);
    double sc = 0.0;
    for (int i = 0; i < tc; ++i) {
      best_take.vals[i] = static_cast<int8_t>(avail[i]);
      sc += need[avail[i]] + 0.45;
    }
    has_take = true;
    best_take_sc = sc;
  }
  for (int c = 0; c < 5; ++c) {
    if (st.token_pool[c] >= kTakeTwoMinPile) {
      double sc = need[c] * 1.9 + 0.75;
      if (sc > best_take_sc) {
        best_take_sc = sc;
        best_take = EngineAction{};
        best_take.type = kActTakeTwo;
        best_take.param = static_cast<int8_t>(c);
        has_take = true;
      }
    }
  }
  if (has_take) {
    out_act = best_take;
    return true;
  }
  auto ms = legal_moves(st);
  if (ms.empty()) return false;
  out_act = ms[rng.next_int(static_cast<int>(ms.size()))];
  return true;
}

inline EngineAction choose_cpp_ismc_move(const GameState& auth_st, int max_rollouts) {
  int my_idx = auth_st.current_player;
  uint32_t ps = public_decision_seed(auth_st);
  GameState fair = redact_for_player(auth_st, my_idx, ps ^ 0x5A5A5A5Au);
  auto moves = legal_moves(fair);
  if (moves.empty()) return EngineAction{kActEndTurn};
  if (fair.awaiting_discard) return cpp_smart_discard(fair, my_idx);
  if (moves.size() == 1) return moves[0];

  uint8_t known[kNumCards];
  std::memset(known, 0, sizeof(known));
  for (int p = 0; p < kNumPiles; ++p) {
    for (int s = 0; s < kPileSlots[p]; ++s) {
      if (fair.decks[p].face_up[s] >= 0) known[fair.decks[p].face_up[s]] = 1;
    }
  }
  uint8_t guaranteed[kNumCards];
  std::memcpy(guaranteed, known, sizeof(known));
  for (uint8_t j = 0; j < fair.players[my_idx].reserved_len; ++j) {
    guaranteed[fair.players[my_idx].reserved[j]] = 1;
  }

  // Instant sole-win shortcut on guaranteed visible cards only!
  for (const auto& m : moves) {
    GameState ns = apply_action(fair, m);
    if (!ns.is_game_over && ns.awaiting_discard && ns.current_player == my_idx) {
      apply_action_in_place(ns, cpp_smart_discard(ns, my_idx));
    }
    if (!ns.is_game_over && ns.awaiting_evolve && ns.current_player == my_idx) {
      std::vector<EngineAction> evs;
      legal_evolutions(ns, ns.players[my_idx], evs);
      for (const auto& e : evs) {
        if (!guaranteed[e.card_idx]) continue;
        GameState after = apply_action(ns, e);
        if (after.is_game_over) {
          int ws[kMaxPlayers];
          if (game_winners(after, ws) == 1 && ws[0] == my_idx) return m;
        }
      }
    }
    if (ns.is_game_over) {
      int ws[kMaxPlayers];
      if (game_winners(ns, ws) == 1 && ws[0] == my_idx) return m;
    }
  }

  const PlayerState& me = fair.players[my_idx];
  int free_slots = kHandLimit - me.tokens_total();
  bool has_full3 = false, has_bres = false;
  for (const auto& m : moves) {
    if (m.type == kActTakeThree && m.param == 3) has_full3 = true;
    if (m.type == kActReserveBoard) has_bres = true;
  }

  std::vector<EngineAction> buys, takes, reserves, lethal_res, evo_res;
  for (const auto& m : moves) {
    if (m.type == kActBuyBoard || m.type == kActBuyReserved || m.type == kActEvolve || m.type == kActEndTurn) {
      buys.push_back(m);
    } else if (m.type == kActTakeThree) {
      if (has_full3 && free_slots >= 3 && m.param < 3) continue;
      takes.push_back(m);
    } else if (m.type == kActTakeTwo) {
      takes.push_back(m);
    } else if (m.type == kActReserveBoard || m.type == kActReserveDeck) {
      if (m.type == kActReserveDeck && has_bres) continue;
      bool is_lethal = false, is_evo = false;
      if (m.type == kActReserveBoard) {
        const CardDef& cd = kCards[m.card_idx];
        for (int i = 0; i < fair.num_players; ++i) {
          if (i == my_idx) continue;
          const PlayerState& opp = fair.players[i];
          if (opp.points + cd.points >= kWinThreshold && can_afford(opp, m.card_idx)) is_lethal = true;
          for (uint8_t k = 0; k < opp.purchased_len; ++k) {
            const CardDef& o = kCards[opp.purchased[k]];
            if (o.can_evolve && o.evolves_to_species == cd.species_idx &&
                opp.meets_evo_cost(o.evo_cost) &&
                opp.points + (cd.points - o.points) >= kWinThreshold) {
              is_lethal = true;
            }
          }
        }
        if (fair.evolve_from_reserved) {
          for (uint8_t k = 0; k < me.purchased_len; ++k) {
            const CardDef& o = kCards[me.purchased[k]];
            if (o.can_evolve && o.evolves_to_species == cd.species_idx) is_evo = true;
          }
        }
      }
      if (is_lethal) lethal_res.push_back(m);
      else if (is_evo) evo_res.push_back(m);
      else reserves.push_back(m);
    }
  }

  auto top_k = [&](const std::vector<EngineAction>& list, int k) {
    if (static_cast<int>(list.size()) <= k) return list;
    std::vector<std::pair<double, int>> sc;
    sc.reserve(list.size());
    for (int i = 0; i < static_cast<int>(list.size()); ++i) {
      GameState ns = apply_action(fair, list[i]);
      if (!ns.is_game_over && ns.awaiting_discard && ns.current_player == my_idx) {
        apply_action_in_place(ns, cpp_smart_discard(ns, my_idx));
      }
      double v = legacy_eval_state(ns, my_idx, known);
      if (!ns.is_game_over && ns.awaiting_evolve && ns.current_player == my_idx) {
        std::vector<EngineAction> evs;
        legal_evolutions(ns, ns.players[my_idx], evs);
        for (const auto& e : evs) {
          if (!guaranteed[e.card_idx]) continue;
          double ev = legacy_eval_state(apply_action(ns, e), my_idx, known);
          if (ev > v) v = ev;
        }
      }
      sc.push_back({v, i});
    }
    std::sort(sc.begin(), sc.end(), [](auto& a, auto& b) { return a.first > b.first; });
    std::vector<EngineAction> out;
    for (int i = 0; i < k; ++i) out.push_back(list[sc[i].second]);
    return out;
  };

  std::vector<EngineAction> cands;
  for (const auto& x : top_k(buys, 7)) cands.push_back(x);
  for (const auto& x : top_k(takes, 5)) cands.push_back(x);
  int pr_added = 0;
  for (const auto& x : lethal_res) if (pr_added++ < 3) cands.push_back(x);
  for (const auto& x : evo_res) if (pr_added++ < 3) cands.push_back(x);
  for (const auto& x : top_k(reserves, 3)) cands.push_back(x);
  if (cands.empty()) return moves[0];
  if (cands.size() == 1) return cands[0];

  int K = static_cast<int>(cands.size());
  int eff_rollouts = fair.awaiting_evolve ? std::min(max_rollouts, std::max(K * 24, 48)) : max_rollouts;
  std::vector<int> visits(K, 0);
  std::vector<double> sum_val(K, 0.0);
  std::vector<GameState> det_cache;
  std::vector<uint32_t> rseeds;

  for (int total = 0; total < eff_rollouts; ++total) {
    int pick = 0;
    if (total < K * 2) {
      pick = total % K;
    } else {
      double log_n = std::log(static_cast<double>(total));
      double best_u = -1e18;
      for (int i = 0; i < K; ++i) {
        double u = sum_val[i] / visits[i] + 0.55 * std::sqrt(log_n / visits[i]);
        if (u > best_u) {
          best_u = u;
          pick = i;
        }
      }
    }
    int v = visits[pick];
    while (static_cast<int>(det_cache.size()) <= v) {
      int iv = static_cast<int>(det_cache.size());
      uint32_t ds = ps ^ (static_cast<uint32_t>(iv + 1) * 0x9E3779B1u);
      det_cache.push_back(redact_for_player(fair, my_idx, ds));
      rseeds.push_back(ds ^ 0x1234567u);
    }
    GameState st = apply_action(det_cache[v], cands[pick]);
    if (!st.is_game_over && st.awaiting_discard && st.current_player == my_idx) {
      apply_action_in_place(st, cpp_smart_discard(st, my_idx));
    }
    Mulberry32 rrng(rseeds[v]);
    int plies = 0;
    while (!st.is_game_over && plies++ < 260) {
      EngineAction a{};
      if (cpp_fast_playout_move(st, rrng, a)) {
        apply_action_in_place(st, a);
      } else {
        st = pass_turn(st);
      }
    }
    double val = 0.0;
    if (st.is_game_over) {
      int ws[kMaxPlayers];
      int nw = game_winners(st, ws);
      bool won = false;
      for (int i = 0; i < nw; ++i) if (ws[i] == my_idx) won = true;
      val = won ? (1.0 / nw) + std::max(0, 120 - plies) * 0.0002
                : static_cast<double>(st.players[my_idx].points) / 250.0;
    } else {
      int my_p = st.players[my_idx].points;
      int max_opp_p = 0;
      for (int p = 0; p < st.num_players; ++p) {
        if (p != my_idx && st.players[p].points > max_opp_p) {
          max_opp_p = st.players[p].points;
        }
      }
      val = (1.0 / static_cast<double>(st.num_players)) + (my_p - max_opp_p) * 0.035;
    }
    visits[pick] += 1;
    sum_val[pick] += val;
  }

  int best_i = 0;
  double best_m = -1e18;
  for (int i = 0; i < K; ++i) {
    if (visits[i] == 0) continue;
    double mean = sum_val[i] / visits[i];
    if (mean > best_m || (mean == best_m && visits[i] > visits[best_i])) {
      best_m = mean;
      best_i = i;
    }
  }
  return cands[best_i];
}

// ---------------- Vectorized Self-Play Pool ----------------
struct SelfPlayPool {
  int num_games = 256;
  int player_mix_mode = 0;  // 0 = mixed 25% 2P / 25% 3P / 50% 4P; 2/3/4 = fixed
  int fast_worlds = 2;
  int fast_m = 4;
  int fast_sims = 32;
  int full_worlds = 4;
  int full_m = 8;
  int full_sims = 128;
  float full_prob = 0.30f;

  std::vector<GameSlot> slots;
  std::vector<TrainingSample> completed_samples;
  std::vector<int> pending_slot_ids;

  uint64_t next_game_seed = 100000;
  int64_t total_games_finished = 0;
  int64_t total_turns_sum = 0;
  int64_t total_stalemates = 0;

  void init(int n_games, uint64_t base_seed, int mix_mode,
            int fw, int fm, int fs, int fullw, int fullm, int fulls, float fprob) {
    num_games = n_games;
    player_mix_mode = mix_mode;
    fast_worlds = fw;
    fast_m = fm;
    fast_sims = fs;
    full_worlds = fullw;
    full_m = fullm;
    full_sims = fulls;
    full_prob = fprob;
    next_game_seed = base_seed;
    slots.resize(num_games);
    completed_samples.clear();
    completed_samples.reserve(65536);

    for (int i = 0; i < num_games; ++i) {
      slots[i].rng = SplitMix64(base_seed + static_cast<uint64_t>(i + 1) * 0x9E3779B97F4A7C15ULL);
      int np = pick_slot_num_players(i, player_mix_mode);
      slots[i].reset_game(np, static_cast<uint32_t>(next_game_seed++));
    }
  }

  void ensure_search_started(GameSlot& slot) {
    while (true) {
      if (slot.rs.gs.is_game_over || slot.rl_steps >= kMaxGameRLSteps) {
        // Flush finished game into completed_samples!
        if (!slot.rs.gs.is_game_over) {
          finish_game_in_place(slot.rs.gs);
        }
        ++total_games_finished;
        total_turns_sum += slot.rs.gs.turn_number;
        if (is_game_stalemate(slot.rs.gs)) {
          ++total_stalemates;
        }
        int final_turn = slot.rs.gs.turn_number;
        for (const auto& rec : slot.episode) {
          TrainingSample ts{};
          std::memcpy(ts.obs_global, rec.obs_global, sizeof(ts.obs_global));
          std::memcpy(ts.obs_cards, rec.obs_cards, sizeof(ts.obs_cards));
          std::memcpy(ts.legal_mask, rec.legal_mask, sizeof(ts.legal_mask));
          std::memcpy(ts.policy_target, rec.policy_target, sizeof(ts.policy_target));
          ts.policy_weight = rec.policy_weight;
          fill_terminal_targets(slot.rs.gs, rec.player_idx, ts.win_target, ts.score_diff);
          ts.rem_turns = std::min(2.0f, static_cast<float>(std::max(0, final_turn - static_cast<int>(rec.turn_number))) / 100.0f);
          completed_samples.push_back(ts);
        }
        uint32_t new_seed = static_cast<uint32_t>(slot.rng.next_u32());
        int next_np = pick_slot_num_players(static_cast<int>(next_game_seed++), player_mix_mode);
        slot.reset_game(next_np, new_seed);
      }

      if (!slot.search.active) {
        bool do_full = (slot.rng.next_double() < static_cast<double>(full_prob));
        slot.search.start(
            slot.rs,
            do_full ? full_worlds : fast_worlds,
            do_full ? full_m : fast_m,
            do_full ? full_sims : fast_sims,
            true,
            do_full,
            slot.rng.next_u64());
      }

      if (slot.search.finished) {
        if (slot.search.chosen_action < 0) {
          apply_rl_pass_in_place(slot.rs);
        } else {
          // KataGo Playout Cap Randomization: only record full-search positions into the
          // replay buffer! Keeps 100% of training samples policy-informative and cuts same-game
          // terminal value correlation by ~4x (preventing value-head memorization).
          if (slot.search.is_full_search) {
            PendingStepRecord rec{};
            std::memcpy(rec.obs_global, slot.search.root_obs_global, sizeof(rec.obs_global));
            std::memcpy(rec.obs_cards, slot.search.root_obs_cards, sizeof(rec.obs_cards));
            std::memcpy(rec.legal_mask, slot.search.root_mask, sizeof(rec.legal_mask));
            std::memcpy(rec.policy_target, slot.search.improved_policy, sizeof(rec.policy_target));
            rec.policy_weight = (slot.search.num_legal > 1) ? 1.0f : 0.0f;
            rec.player_idx = static_cast<int8_t>(slot.search.root_viewer);
            rec.turn_number = slot.rs.gs.turn_number;
            slot.episode.push_back(rec);
          }

          apply_rl_action_in_place(slot.rs, slot.search.chosen_action);
          ++slot.rl_steps;
        }
        slot.search.active = false;
        slot.search.finished = false;
        continue;
      }
      break;
    }
  }

  int step_collect(float* out_global, float* out_cards, uint8_t* out_mask) {
    // Advance any completed games sequentially first (very fast, keeps completed_samples lock-free!)
    pending_slot_ids.clear();
    for (int i = 0; i < num_games; ++i) {
      ensure_search_started(slots[i]);
      if (slots[i].search.awaiting_root_eval || slots[i].search.awaiting_leaf_eval) {
        pending_slot_ids.push_back(i);
      }
    }
    int B = static_cast<int>(pending_slot_ids.size());
    #pragma omp parallel for schedule(static) if(B >= 16)
    for (int bi = 0; bi < B; ++bi) {
      const GameSlot& slot = slots[pending_slot_ids[bi]];
      slot.search.fill_pending_obs(
          out_global + static_cast<size_t>(bi) * kGlobalDim,
          out_cards + static_cast<size_t>(bi) * kNumCardSlots * kCardFeatDim,
          out_mask + static_cast<size_t>(bi) * kNumActions);
    }
    return B;
  }

  void step_apply(const float* logits, const float* win_probs) {
    int B = static_cast<int>(pending_slot_ids.size());
    #pragma omp parallel for schedule(static) if(B >= 16)
    for (int bi = 0; bi < B; ++bi) {
      GameSlot& slot = slots[pending_slot_ids[bi]];
      slot.search.receive_eval(
          logits + static_cast<size_t>(bi) * kNumActions,
          win_probs + static_cast<size_t>(bi) * kMaxSeats);
    }
  }
};

// ---------------- Batched Arena Eval Pool (Full N-Seat Rotation: 2P/3P/4P) ----------------
// opponent_mode: 0 = Model B (same pool returns model_id=1), 1 = C++ Legacy1Ply, 2 = C++ ISMC-320
struct ArenaSlot {
  RLState rs;
  MultiWorldSearch search;
  SplitMix64 rng{1};
  int challenger_seat = 0;  // 0 .. num_players-1
  int rl_steps = 0;
  bool done = false;
  float challenger_score = 0.0f;  // 1.0 sole win, 1.0/k shared win, 0.0 loss
  int final_turns = 0;
  bool stalemate = false;
};

struct ArenaPool {
  int num_players = 2;
  int num_games = 0;
  int opponent_mode = 1;  // 0=ModelB, 1=Legacy1Ply, 2=ISMC-320
  int ismc_rollouts = 320;
  int ch_worlds = 4, ch_m = 16, ch_sims = 256;
  int op_worlds = 4, op_m = 16, op_sims = 256;

  std::vector<ArenaSlot> slots;
  std::vector<int> pending_slot_ids;
  std::vector<int> pending_model_ids;

  void init_rotated(
      int n_players,
      int num_seeds,
      uint32_t seed_base,
      uint32_t seed_stride,
      int opp_mode,
      int ch_D, int ch_M, int ch_S,
      int op_D, int op_M, int op_S) {
    num_players = std::clamp(n_players, 2, 4);
    num_games = num_seeds * num_players;
    opponent_mode = opp_mode;
    ch_worlds = ch_D; ch_m = ch_M; ch_sims = ch_S;
    op_worlds = op_D; op_m = op_M; op_sims = op_S;
    slots.resize(num_games);
    for (int p = 0; p < num_seeds; ++p) {
      uint32_t deck_seed = seed_base + static_cast<uint32_t>(p) * seed_stride;
      for (int seat = 0; seat < num_players; ++seat) {
        int idx = p * num_players + seat;
        ArenaSlot& s = slots[idx];
        s.rs = RLState::from_game(create_game(num_players, deck_seed, true));
        s.challenger_seat = seat;
        s.rl_steps = 0;
        s.done = false;
        s.challenger_score = 0.0f;
        s.final_turns = 0;
        s.stalemate = false;
        s.search.active = false;
        s.search.finished = false;
        s.rng = SplitMix64(0xCAFEBABE12345678ULL ^ static_cast<uint64_t>(idx + 1) * 0x9E3779B97F4A7C15ULL);
      }
    }
  }

  void advance_non_neural(ArenaSlot& s) {
    while (!s.done) {
      if (s.rs.gs.is_game_over || s.rl_steps >= kMaxGameRLSteps) {
        if (!s.rs.gs.is_game_over) finish_game_in_place(s.rs.gs);
        int ws[kMaxPlayers];
        int nw = game_winners(s.rs.gs, ws);
        bool won = false;
        for (int i = 0; i < nw; ++i) if (ws[i] == s.challenger_seat) won = true;
        s.challenger_score = (won && nw > 0) ? (1.0f / static_cast<float>(nw)) : 0.0f;
        s.final_turns = s.rs.gs.turn_number;
        s.stalemate = is_game_stalemate(s.rs.gs);
        s.done = true;
        return;
      }

      if (s.search.active && s.search.finished) {
        if (s.search.chosen_action < 0) {
          apply_rl_pass_in_place(s.rs);
        } else {
          apply_rl_action_in_place(s.rs, s.search.chosen_action);
          ++s.rl_steps;
        }
        s.search.active = false;
        s.search.finished = false;
        continue;
      }

      if (s.search.active) return;  // awaiting eval

      bool is_challenger = (s.rs.gs.current_player == s.challenger_seat);
      if (!is_challenger && opponent_mode != 0) {
        // C++ sparring opponent turn (Legacy1Ply or ISMC-320)
        auto ms = legal_moves(s.rs.gs);
        if (ms.empty()) {
          apply_rl_pass_in_place(s.rs);
        } else {
          EngineAction act = (opponent_mode == 1)
                                 ? choose_cpp_legacy_move(s.rs.gs)
                                 : choose_cpp_ismc_move(s.rs.gs, ismc_rollouts);
          apply_action_in_place(s.rs.gs, act);
          ++s.rl_steps;
        }
        continue;
      }

      // Neural player turn (Model A or Model B): strictly symmetric public-only search seed!
      uint64_t pub_seed = static_cast<uint64_t>(public_decision_seed(s.rs.gs)) ^
                          (static_cast<uint64_t>(s.rs.pending_discard_count) << 33);
      if (is_challenger) {
        s.search.start(s.rs, ch_worlds, ch_m, ch_sims, false, true, pub_seed);
      } else {
        s.search.start(s.rs, op_worlds, op_m, op_sims, false, true, pub_seed);
      }
      if (s.search.finished) continue;
      return;
    }
  }

  int step_collect(float* out_global, float* out_cards, uint8_t* out_mask, int32_t* out_model_id) {
    // Advance non-neural opponents in parallel via OpenMP (huge speedup for ISMC-320!)
    #pragma omp parallel for schedule(dynamic, 1) if(num_games >= 4)
    for (int i = 0; i < num_games; ++i) {
      advance_non_neural(slots[i]);
    }

    pending_slot_ids.clear();
    pending_model_ids.clear();
    for (int i = 0; i < num_games; ++i) {
      if (!slots[i].done &&
          (slots[i].search.awaiting_root_eval || slots[i].search.awaiting_leaf_eval)) {
        pending_slot_ids.push_back(i);
        int mid = (slots[i].search.root_viewer == slots[i].challenger_seat) ? 0 : 1;
        pending_model_ids.push_back(mid);
      }
    }
    int B = static_cast<int>(pending_slot_ids.size());
    #pragma omp parallel for schedule(static) if(B >= 16)
    for (int bi = 0; bi < B; ++bi) {
      const ArenaSlot& s = slots[pending_slot_ids[bi]];
      s.search.fill_pending_obs(
          out_global + static_cast<size_t>(bi) * kGlobalDim,
          out_cards + static_cast<size_t>(bi) * kNumCardSlots * kCardFeatDim,
          out_mask + static_cast<size_t>(bi) * kNumActions);
      out_model_id[bi] = pending_model_ids[bi];
    }
    return B;
  }

  void step_apply(const float* logits, const float* win_probs) {
    int B = static_cast<int>(pending_slot_ids.size());
    #pragma omp parallel for schedule(static) if(B >= 16)
    for (int bi = 0; bi < B; ++bi) {
      slots[pending_slot_ids[bi]].search.receive_eval(
          logits + static_cast<size_t>(bi) * kNumActions,
          win_probs + static_cast<size_t>(bi) * kMaxSeats);
    }
  }
};

// ---------------- Single-Position Search Session (for Dart Bridge & CPU Latency Benchmark) ----------------
struct SingleSearch {
  MultiWorldSearch search;
};

}  // namespace

}  // namespace pokezero

// ===================== C ABI EXPORTS =====================
extern "C" {

using namespace pokezero;

int pz_global_dim() { return kGlobalDim; }
int pz_num_card_slots() { return kNumCardSlots; }
int pz_card_feat_dim() { return kCardFeatDim; }
int pz_num_actions() { return kNumActions; }
int pz_max_seats() { return kMaxSeats; }

// ---- Self-Play Pool ----
void* pz_pool_create(int num_games, uint64_t base_seed, int player_mix_mode,
                     int fast_worlds, int fast_m, int fast_sims,
                     int full_worlds, int full_m, int full_sims,
                     float full_prob) {
  auto* pool = new SelfPlayPool();
  pool->init(num_games, base_seed, player_mix_mode, fast_worlds, fast_m, fast_sims,
             full_worlds, full_m, full_sims, full_prob);
  return pool;
}

void pz_pool_destroy(void* ptr) {
  delete static_cast<SelfPlayPool*>(ptr);
}

int pz_pool_step_collect(void* ptr, float* out_global, float* out_cards, uint8_t* out_mask) {
  return static_cast<SelfPlayPool*>(ptr)->step_collect(out_global, out_cards, out_mask);
}

void pz_pool_step_apply(void* ptr, const float* logits, const float* win_probs) {
  static_cast<SelfPlayPool*>(ptr)->step_apply(logits, win_probs);
}

int pz_pool_completed_count(void* ptr) {
  return static_cast<int>(static_cast<SelfPlayPool*>(ptr)->completed_samples.size());
}

void pz_pool_stats(void* ptr, int64_t* out_games, int64_t* out_turns_sum, int64_t* out_stalemates) {
  auto* p = static_cast<SelfPlayPool*>(ptr);
  *out_games = p->total_games_finished;
  *out_turns_sum = p->total_turns_sum;
  *out_stalemates = p->total_stalemates;
}

int pz_pool_drain_samples(
    void* ptr,
    int max_count,
    float* out_global,
    float* out_cards,
    uint8_t* out_mask,
    float* out_policy,
    float* out_policy_weight,
    float* out_win_target,
    float* out_score_diff,
    float* out_rem_turns) {
  auto* p = static_cast<SelfPlayPool*>(ptr);
  int n = std::min(max_count, static_cast<int>(p->completed_samples.size()));
  for (int i = 0; i < n; ++i) {
    const TrainingSample& s = p->completed_samples[i];
    std::memcpy(out_global + static_cast<size_t>(i) * kGlobalDim, s.obs_global, sizeof(s.obs_global));
    std::memcpy(out_cards + static_cast<size_t>(i) * kNumCardSlots * kCardFeatDim, s.obs_cards, sizeof(s.obs_cards));
    std::memcpy(out_mask + static_cast<size_t>(i) * kNumActions, s.legal_mask, sizeof(s.legal_mask));
    std::memcpy(out_policy + static_cast<size_t>(i) * kNumActions, s.policy_target, sizeof(s.policy_target));
    out_policy_weight[i] = s.policy_weight;
    std::memcpy(out_win_target + static_cast<size_t>(i) * kMaxSeats, s.win_target, sizeof(s.win_target));
    std::memcpy(out_score_diff + static_cast<size_t>(i) * kMaxSeats, s.score_diff, sizeof(s.score_diff));
    out_rem_turns[i] = s.rem_turns;
  }
  if (n > 0) {
    p->completed_samples.erase(p->completed_samples.begin(), p->completed_samples.begin() + n);
  }
  return n;
}

// ---- Batched Arena Pool ----
void* pz_arena_create(
    int num_players, int num_seeds, uint32_t seed_base, uint32_t seed_stride,
    int opp_mode, int ismc_rollouts,
    int ch_D, int ch_M, int ch_S,
    int op_D, int op_M, int op_S) {
  auto* a = new ArenaPool();
  a->ismc_rollouts = ismc_rollouts;
  a->init_rotated(num_players, num_seeds, seed_base, seed_stride, opp_mode, ch_D, ch_M, ch_S, op_D, op_M, op_S);
  return a;
}

void pz_arena_destroy(void* ptr) {
  delete static_cast<ArenaPool*>(ptr);
}

int pz_arena_step_collect(void* ptr, float* out_global, float* out_cards,
                          uint8_t* out_mask, int32_t* out_model_id) {
  return static_cast<ArenaPool*>(ptr)->step_collect(out_global, out_cards, out_mask, out_model_id);
}

void pz_arena_step_apply(void* ptr, const float* logits, const float* win_probs) {
  static_cast<ArenaPool*>(ptr)->step_apply(logits, win_probs);
}

void pz_arena_results(void* ptr, float* out_scores, int32_t* out_turns, uint8_t* out_stalemates) {
  auto* a = static_cast<ArenaPool*>(ptr);
  for (int i = 0; i < a->num_games; ++i) {
    out_scores[i] = a->slots[i].challenger_score;
    out_turns[i] = a->slots[i].final_turns;
    out_stalemates[i] = a->slots[i].stalemate ? 1 : 0;
  }
}

// ---- Single-Game Interactive / Bridge Helpers (for Slice C Dart Arena & Unit Tests) ----
void* pz_game_create(int num_players, uint32_t seed, int evolve_from_reserved) {
  auto* rs = new RLState();
  *rs = RLState::from_game(create_game(num_players, seed, evolve_from_reserved != 0));
  return rs;
}

void pz_game_destroy(void* ptr) { delete static_cast<RLState*>(ptr); }

void* pz_game_clone(void* ptr) {
  auto* copy = new RLState(*static_cast<RLState*>(ptr));
  return copy;
}

int pz_game_is_over(void* ptr) { return static_cast<RLState*>(ptr)->gs.is_game_over ? 1 : 0; }
int pz_game_current_player(void* ptr) { return static_cast<RLState*>(ptr)->gs.current_player; }
int pz_game_turn_number(void* ptr) { return static_cast<RLState*>(ptr)->gs.turn_number; }
int pz_game_awaiting_discard(void* ptr) { return static_cast<RLState*>(ptr)->gs.awaiting_discard ? 1 : 0; }
int pz_game_awaiting_evolve(void* ptr) { return static_cast<RLState*>(ptr)->gs.awaiting_evolve ? 1 : 0; }
int pz_game_player_points(void* ptr, int idx) { return static_cast<RLState*>(ptr)->gs.players[idx].points; }

float pz_game_player_score(void* ptr, int idx) {
  const GameState& gs = static_cast<RLState*>(ptr)->gs;
  if (!gs.is_game_over) return 1.0f / static_cast<float>(gs.num_players);
  int ws[kMaxPlayers];
  int nw = game_winners(gs, ws);
  for (int i = 0; i < nw; ++i) {
    if (ws[i] == idx && nw > 0) return 1.0f / static_cast<float>(nw);
  }
  return 0.0f;
}

int pz_game_legal_mask(void* ptr, uint8_t* out_mask) {
  return legal_rl_mask(*static_cast<RLState*>(ptr), out_mask);
}

void pz_game_encode_obs(void* ptr, int viewer_idx, float* out_global, float* out_cards) {
  encode_obs(*static_cast<RLState*>(ptr), viewer_idx, out_global, out_cards);
}

int pz_game_apply_rl_action(void* ptr, int act_id) {
  try {
    apply_rl_action_in_place(*static_cast<RLState*>(ptr), act_id);
    return 1;
  } catch (...) {
    return 0;
  }
}

void pz_game_pass(void* ptr) {
  apply_rl_pass_in_place(*static_cast<RLState*>(ptr));
}

// Mutates hidden state ONLY (for Python invariance tests): swaps opp's blind slot 0 with
// same-tier drawPile tail, reverses all drawPiles, changes rng_seed.
int pz_game_mutate_hidden_for_test(void* ptr, int opp_idx) {
  GameState& gs = static_cast<RLState*>(ptr)->gs;
  PlayerState& opp = gs.players[opp_idx];
  if (opp.reserved_len == 0 || !opp.is_blind_reserved_slot(0)) return 0;
  int8_t orig = opp.reserved[0];
  int pile = kCards[orig].pile;
  DeckState& d = gs.decks[pile];
  if (d.remaining() < 2) return 0;
  int8_t sw = d.draw_pile[d.draw_tail - 1];
  d.draw_pile[d.draw_tail - 1] = orig;
  opp.reserved[0] = sw;
  for (int p = 0; p < kNumPiles; ++p) {
    DeckState& dp = gs.decks[p];
    std::reverse(dp.draw_pile + dp.draw_head, dp.draw_pile + dp.draw_tail);
  }
  gs.rng_seed ^= 0xDEADBEEFu;
  return 1;
}

// Single-position multi-world Gumbel search stepper (works with any Python/PyTorch eval fn).
void* pz_search_create() { return new SingleSearch(); }
void pz_search_destroy(void* ptr) { delete static_cast<SingleSearch*>(ptr); }

int pz_search_start(void* sptr, void* gptr, int D, int m, int total_sims, int add_gumbel) {
  auto* ss = static_cast<SingleSearch*>(sptr);
  const RLState& rs = *static_cast<RLState*>(gptr);
  uint64_t pub_seed = static_cast<uint64_t>(public_decision_seed(rs.gs)) ^
                      (static_cast<uint64_t>(rs.pending_discard_count) << 33);
  ss->search.start(rs, D, m, total_sims, add_gumbel != 0, true, pub_seed);
  return ss->search.finished ? 1 : 0;
}

int pz_search_needs_eval(void* sptr, float* out_global, float* out_cards, uint8_t* out_mask) {
  auto* ss = static_cast<SingleSearch*>(sptr);
  if (ss->search.finished) return 0;
  if (ss->search.awaiting_root_eval || ss->search.awaiting_leaf_eval) {
    ss->search.fill_pending_obs(out_global, out_cards, out_mask);
    return 1;
  }
  return 0;
}

int pz_search_apply_eval(void* sptr, const float* logits, const float* win_probs) {
  auto* ss = static_cast<SingleSearch*>(sptr);
  ss->search.receive_eval(logits, win_probs);
  return ss->search.finished ? 1 : 0;
}

int pz_search_result(void* sptr, float* out_policy) {
  auto* ss = static_cast<SingleSearch*>(sptr);
  if (out_policy != nullptr) {
    std::memcpy(out_policy, ss->search.improved_policy, sizeof(float) * kNumActions);
  }
  return ss->search.chosen_action;
}

// Decode a complete EngineAction from an RL action id (or full discard vector) to canonical string
// for cross-language Dart Arena bridge!
int pz_game_describe_rl_action(void* gptr, int act_id, char* out_buf, int buf_len) {
  const RLState& rs = *static_cast<RLState*>(gptr);
  if (act_id >= 62 && act_id < 68) {
    std::string s = "DISCARD_ONE:" + std::to_string(act_id - 62);
    int n = std::min(buf_len - 1, static_cast<int>(s.size()));
    std::memcpy(out_buf, s.data(), n);
    out_buf[n] = '\0';
    return n;
  }
  try {
    EngineAction a = decode_rl_action_to_engine(rs, act_id);
    std::string s = canonical_action_str(a);
    int n = std::min(buf_len - 1, static_cast<int>(s.size()));
    std::memcpy(out_buf, s.data(), n);
    out_buf[n] = '\0';
    return n;
  } catch (...) {
    if (buf_len > 0) out_buf[0] = '\0';
    return -1;
  }
}

// Apply an EngineAction described in canonical format (used by Dart Arena bridge to sync opponent moves!).
int pz_game_apply_canonical_action(void* gptr, const char* spec_cstr) {
  RLState& rs = *static_cast<RLState*>(gptr);
  std::string spec(spec_cstr);
  if (spec == "PASS") {
    apply_rl_pass_in_place(rs);
    return 1;
  }
  auto find_card = [](const std::string& cid) -> int8_t {
    for (int i = 0; i < kNumCards; ++i) {
      if (cid == kCards[i].id) return static_cast<int8_t>(i);
    }
    return -1;
  };
  auto parse_col = [](const std::string& s) -> int8_t {
    for (int c = 0; c < 5; ++c) if (s == kColorNames[c]) return static_cast<int8_t>(c);
    return -1;
  };
  auto split = [](const std::string& s, char d) {
    std::vector<std::string> res;
    size_t start = 0;
    while (true) {
      size_t pos = s.find(d, start);
      if (pos == std::string::npos) { res.push_back(s.substr(start)); break; }
      res.push_back(s.substr(start, pos - start));
      start = pos + 1;
    }
    return res;
  };

  try {
    EngineAction a{};
    if (spec == "END_TURN") {
      a.type = kActEndTurn;
    } else {
      auto parts = split(spec, ':');
      if (parts.size() < 2) return 0;
      if (parts[0] == "TAKE_THREE") {
        a.type = kActTakeThree;
        auto cs = split(parts[1], ',');
        if (cs.empty() || cs.size() > 3) return 0;
        a.param = static_cast<int8_t>(cs.size());
        for (size_t i = 0; i < cs.size(); ++i) a.vals[i] = parse_col(cs[i]);
      } else if (parts[0] == "TAKE_TWO") {
        a.type = kActTakeTwo;
        a.param = parse_col(parts[1]);
      } else if (parts[0] == "RESERVE") {
        if (parts.size() < 3) return 0;
        if (parts[1] == "B") {
          a.type = kActReserveBoard;
          a.card_idx = find_card(parts[2]);
          if (a.card_idx < 0) return 0;
        } else if (parts[1] == "D") {
          a.type = kActReserveDeck;
          a.param = static_cast<int8_t>(std::stoi(parts[2]));
        } else {
          return 0;
        }
      } else if (parts[0] == "BUY") {
        if (parts.size() < 3) return 0;
        a.type = (parts[1] == "B") ? kActBuyBoard : kActBuyReserved;
        a.card_idx = find_card(parts[2]);
        if (a.card_idx < 0) return 0;
      } else if (parts[0] == "DISCARD") {
        a.type = kActDiscard;
        auto ps = split(parts[1], ',');
        if (ps.size() != 6) return 0;
        for (int i = 0; i < 6; ++i) a.vals[i] = static_cast<int8_t>(std::stoi(ps[i]));
      } else if (parts[0] == "EVOLVE") {
        a.type = kActEvolve;
        auto arrow = parts[1].find("->");
        if (arrow == std::string::npos) return 0;
        a.from_card_idx = find_card(parts[1].substr(0, arrow));
        a.card_idx = find_card(parts[1].substr(arrow + 2));
        if (a.from_card_idx < 0 || a.card_idx < 0) return 0;
      } else {
        return 0;
      }
    }
    apply_action_in_place(rs.gs, a);
    for (int i = 0; i < 6; ++i) rs.pending_discard[i] = 0;
    rs.pending_discard_count = 0;
    return 1;
  } catch (...) {
    return 0;
  }
}

int pz_game_fingerprint(void* gptr, char* out_buf, int buf_len) {
  std::string fp = state_fingerprint(static_cast<RLState*>(gptr)->gs);
  int n = std::min(buf_len - 1, static_cast<int>(fp.size()));
  std::memcpy(out_buf, fp.data(), n);
  out_buf[n] = '\0';
  return n;
}

// Fast OpenMP parallel fair ISMC self-play generator for optional Stage-0 warm-start (2P/3P/4P).
// Every move is strictly fair (redact_for_player inside choose_cpp_ismc_move, zero peeking).
int pz_generate_ismc_games(
    int num_games,
    uint32_t seed_base,
    int player_mix_mode,
    int rollouts,
    int max_samples,
    float* out_global,
    float* out_cards,
    uint8_t* out_mask,
    float* out_policy,
    float* out_policy_weight,
    float* out_win_target,
    float* out_score_diff,
    float* out_rem_turns) {
  if (num_games <= 0 || max_samples <= 0) return 0;
  std::vector<std::vector<TrainingSample>> per_game(num_games);

  #pragma omp parallel for schedule(dynamic, 1)
  for (int g = 0; g < num_games; ++g) {
    int np = pick_slot_num_players(g, player_mix_mode);
    RLState rs = RLState::from_game(create_game(np, seed_base + static_cast<uint32_t>(g) * 97u, true));
    std::vector<PendingStepRecord> ep;
    ep.reserve(128);
    int guard = 0;
    while (!rs.gs.is_game_over && guard++ < kMaxGameRLSteps) {
      uint8_t mask[kNumActions];
      int n_leg = legal_rl_mask(rs, mask);
      if (n_leg == 0) {
        apply_rl_pass_in_place(rs);
        continue;
      }
      if (rs.gs.awaiting_discard) {
        EngineAction da = cpp_smart_discard(rs.gs, rs.gs.current_player);
        for (int t = 0; t < 6; ++t) {
          for (int k = 0; k < da.vals[t] && rs.gs.awaiting_discard; ++k) {
            uint8_t dm[kNumActions];
            int dl = legal_rl_mask(rs, dm);
            PendingStepRecord rec{};
            encode_obs(rs, rs.gs.current_player, rec.obs_global, rec.obs_cards);
            std::memcpy(rec.legal_mask, dm, sizeof(dm));
            std::memset(rec.policy_target, 0, sizeof(rec.policy_target));
            rec.policy_target[62 + t] = 1.0f;
            rec.policy_weight = (dl > 1) ? 1.0f : 0.0f;
            rec.player_idx = static_cast<int8_t>(rs.gs.current_player);
            rec.turn_number = rs.gs.turn_number;
            ep.push_back(rec);
            apply_rl_action_in_place(rs, 62 + t);
          }
        }
        continue;
      }

      EngineAction act = choose_cpp_ismc_move(rs.gs, rollouts);
      int rid = encode_engine_action_to_rl(rs.gs, act);
      if (rid < 0 || !mask[rid]) {
        apply_action_in_place(rs.gs, act);
        continue;
      }
      PendingStepRecord rec{};
      encode_obs(rs, rs.gs.current_player, rec.obs_global, rec.obs_cards);
      std::memcpy(rec.legal_mask, mask, sizeof(mask));
      std::memset(rec.policy_target, 0, sizeof(rec.policy_target));
      rec.policy_target[rid] = 1.0f;
      rec.policy_weight = (n_leg > 1) ? 1.0f : 0.0f;
      rec.player_idx = static_cast<int8_t>(rs.gs.current_player);
      rec.turn_number = rs.gs.turn_number;
      ep.push_back(rec);
      apply_rl_action_in_place(rs, rid);
    }

    if (!rs.gs.is_game_over) finish_game_in_place(rs.gs);
    int final_turn = rs.gs.turn_number;
    per_game[g].reserve(ep.size());
    for (const auto& rec : ep) {
      TrainingSample ts{};
      std::memcpy(ts.obs_global, rec.obs_global, sizeof(ts.obs_global));
      std::memcpy(ts.obs_cards, rec.obs_cards, sizeof(ts.obs_cards));
      std::memcpy(ts.legal_mask, rec.legal_mask, sizeof(ts.legal_mask));
      std::memcpy(ts.policy_target, rec.policy_target, sizeof(ts.policy_target));
      ts.policy_weight = rec.policy_weight;
      fill_terminal_targets(rs.gs, rec.player_idx, ts.win_target, ts.score_diff);
      ts.rem_turns = std::min(2.0f, static_cast<float>(std::max(0, final_turn - static_cast<int>(rec.turn_number))) / 100.0f);
      per_game[g].push_back(ts);
    }
  }

  int written = 0;
  for (int g = 0; g < num_games && written < max_samples; ++g) {
    for (const auto& s : per_game[g]) {
      if (written >= max_samples) break;
      std::memcpy(out_global + static_cast<size_t>(written) * kGlobalDim, s.obs_global, sizeof(s.obs_global));
      std::memcpy(out_cards + static_cast<size_t>(written) * kNumCardSlots * kCardFeatDim, s.obs_cards, sizeof(s.obs_cards));
      std::memcpy(out_mask + static_cast<size_t>(written) * kNumActions, s.legal_mask, sizeof(s.legal_mask));
      std::memcpy(out_policy + static_cast<size_t>(written) * kNumActions, s.policy_target, sizeof(s.policy_target));
      out_policy_weight[written] = s.policy_weight;
      std::memcpy(out_win_target + static_cast<size_t>(written) * kMaxSeats, s.win_target, sizeof(s.win_target));
      std::memcpy(out_score_diff + static_cast<size_t>(written) * kMaxSeats, s.score_diff, sizeof(s.score_diff));
      out_rem_turns[written] = s.rem_turns;
      ++written;
    }
  }
  return written;
}

}  // extern "C"
