// Strict fair information-set feature encoder for unified 2P/3P/4P Splendor: Pokémon.
// Invariant: NEVER reads draw_pile contents, rng_seed, or opponent blind-reserved identities.
// Relative-seat layout (r = 0..3): r=0 is viewer, r=1..N-1 clockwise; inactive seats (r>=N) zeroed.
#pragma once

#include <algorithm>
#include <cassert>
#include <cmath>
#include <cstdint>
#include <cstring>

#include "action_map.hpp"

namespace pokezero {

constexpr int kMaxSeats = 4;
constexpr int kGlobalDim = 176;
constexpr int kSeatBlockOffset = 79;  // obs_global[79 + r*24] == seat_active[r]
constexpr int kSeatBlockStride = 24;
constexpr int kNumCardSlots = 26;  // 0..13 board, 14..16 r0 res, 17..19 r1 res, 20..22 r2 res, 23..25 r3 res
constexpr int kCardFeatDim = 58;
constexpr int kCardSlotGroups = 8; // 0..4 board piles, 5 my_res, 6 opp_open_res, 7 opp_blind_res

inline constexpr float kPileInitSizes[5] = {35.0f, 30.0f, 15.0f, 5.0f, 5.0f};
inline constexpr float kColorInitByPlayers[5] = {4.0f, 4.0f, 4.0f, 5.0f, 7.0f};

// Helper: compute effective PlayerState tokens accounting for pending_discard (if player == current_player).
inline PlayerState effective_player_view(const RLState& rs, int player_idx) {
  PlayerState p = rs.gs.players[player_idx];
  if (rs.gs.awaiting_discard && player_idx == rs.gs.current_player && rs.pending_discard_count > 0) {
    for (int t = 0; t < 6; ++t) {
      p.tokens[t] = static_cast<int8_t>(p.tokens[t] - rs.pending_discard[t]);
    }
  }
  return p;
}

inline void encode_obs(
    const RLState& rs,
    int viewer_idx,
    float out_global[kGlobalDim],
    float out_cards[kNumCardSlots * kCardFeatDim]) {
  const GameState& st = rs.gs;
  const int N = static_cast<int>(st.num_players);
  assert(N >= 2 && N <= 4);
  assert(viewer_idx >= 0 && viewer_idx < N);

  std::memset(out_global, 0, sizeof(float) * kGlobalDim);
  std::memset(out_cards, 0, sizeof(float) * kNumCardSlots * kCardFeatDim);

  // Build relative-seat views: rel_pl[r] is player (viewer_idx + r) % N for r < N.
  int rel_abs_idx[kMaxSeats] = {-1, -1, -1, -1};
  PlayerState rel_pl[kMaxSeats];
  for (int r = 0; r < N; ++r) {
    rel_abs_idx[r] = (viewer_idx + r) % N;
    rel_pl[r] = effective_player_view(rs, rel_abs_idx[r]);
  }
  const PlayerState& me = rel_pl[0];

  // Publicly visible board species max points
  int8_t board_species_max_pts[kNumSpecies];
  std::memset(board_species_max_pts, -1, sizeof(board_species_max_pts));
  for (int p = 0; p < 3; ++p) {
    for (int s = 0; s < kPileSlots[p]; ++s) {
      int8_t cid = st.decks[p].face_up[s];
      if (cid >= 0) {
        const CardDef& c = kCards[cid];
        if (c.points > board_species_max_pts[c.species_idx]) {
          board_species_max_pts[c.species_idx] = c.points;
        }
      }
    }
  }

  // Per-relative-seat publicly deducible accessible species (board + seat's visible reserved)
  int8_t seat_vis_species[kMaxSeats][kNumSpecies];
  int seat_max_buy_vp[kMaxSeats] = {0, 0, 0, 0};
  int seat_max_evo_vp[kMaxSeats] = {0, 0, 0, 0};
  int seat_blind_cnt[kMaxSeats] = {0, 0, 0, 0};

  auto max_evo_gain = [&](const PlayerState& pl, const int8_t vis_pts[kNumSpecies]) -> int {
    int best = 0;
    for (uint8_t i = 0; i < pl.purchased_len; ++i) {
      const CardDef& owned = kCards[pl.purchased[i]];
      if (!owned.can_evolve || !pl.meets_evo_cost(owned.evo_cost)) continue;
      int8_t tp = vis_pts[owned.evolves_to_species];
      if (tp >= 0) {
        int gain = static_cast<int>(tp) - static_cast<int>(owned.points);
        if (gain > best) best = gain;
      }
    }
    return best;
  };

  for (int r = 0; r < N; ++r) {
    std::memcpy(seat_vis_species[r], board_species_max_pts, sizeof(board_species_max_pts));
    const PlayerState& pl = rel_pl[r];
    for (uint8_t j = 0; j < pl.reserved_len; ++j) {
      bool is_blind = pl.is_blind_reserved_slot(j);
      if (is_blind) seat_blind_cnt[r] += 1;
      // Only r==0 knows own blind cards; opponents' blind cards are strictly hidden!
      if (r != 0 && is_blind) continue;
      int8_t cid = pl.reserved[j];
      const CardDef& c = kCards[cid];
      if (st.evolve_from_reserved && c.kind == kKindNormal &&
          c.points > seat_vis_species[r][c.species_idx]) {
        seat_vis_species[r][c.species_idx] = c.points;
      }
      if (can_afford(pl, cid) && c.points > seat_max_buy_vp[r]) {
        seat_max_buy_vp[r] = c.points;
      }
    }
    for (int bslot = 0; bslot < 14; ++bslot) {
      int8_t cid = st.decks[kBoardSlotPile[bslot]].face_up[kBoardSlotIdx[bslot]];
      if (cid >= 0 && can_afford(pl, cid) && kCards[cid].points > seat_max_buy_vp[r]) {
        seat_max_buy_vp[r] = kCards[cid].points;
      }
    }
    seat_max_evo_vp[r] = max_evo_gain(pl, seat_vis_species[r]);
  }

  int leader_pts = 0;
  for (int r = 0; r < N; ++r) {
    if (rel_pl[r].points > leader_pts) leader_pts = rel_pl[r].points;
  }

  // ---------------- Global features (exact 176 floats) ----------------
  int g = 0;
  // [0..2]: phase one-hot (3)
  if (st.awaiting_discard) {
    out_global[1] = 1.0f;
  } else if (st.awaiting_evolve) {
    out_global[2] = 1.0f;
  } else {
    out_global[0] = 1.0f;
  }
  g = 3;

  // [3]: remaining discards (1)
  out_global[g++] = static_cast<float>(rs.remaining_discards()) / 3.0f;
  // [4..9]: pending discard (6)
  for (int t = 0; t < 6; ++t) {
    out_global[g++] = static_cast<float>(rs.pending_discard[t]) / 3.0f;
  }
  // [10..14]: turn & round metadata (5)
  out_global[g++] = std::min(2.0f, static_cast<float>(st.turn_number) / 100.0f);
  out_global[g++] = static_cast<float>(st.turn_number - st.last_progress_turn) / 100.0f;
  out_global[g++] = (st.end_triggered_by >= 0) ? 1.0f : 0.0f;
  out_global[g++] = st.evolve_from_reserved ? 1.0f : 0.0f;
  out_global[g++] = static_cast<float>(leader_pts) / 18.0f;

  // [15..17]: num_players one-hot [2P, 3P, 4P] (3)
  out_global[g + (N - 2)] = 1.0f;
  g += 3;

  // [18..21]: viewer position within round order one-hot (4)
  int my_round_pos = (viewer_idx - static_cast<int>(st.round_start_index) + N) % N;
  out_global[g + my_round_pos] = 1.0f;
  g += 4;

  // [22..27]: bank supply normalized by initial player-count pool (6)
  const float color_init = kColorInitByPlayers[N];
  for (int c = 0; c < 5; ++c) {
    out_global[g++] = static_cast<float>(st.token_pool[c]) / color_init;
  }
  out_global[g++] = static_cast<float>(st.token_pool[5]) / 5.0f;

  // [28..33]: raw bank supply / 7.0 (6)
  for (int t = 0; t < 6; ++t) {
    out_global[g++] = static_cast<float>(st.token_pool[t]) / 7.0f;
  }

  // [34..38]: take-2 available flags (5)
  for (int c = 0; c < 5; ++c) {
    out_global[g++] = (st.token_pool[c] >= kTakeTwoMinPile) ? 1.0f : 0.0f;
  }

  // [39..43]: exact public drawPile remaining counts (5)
  for (int p = 0; p < kNumPiles; ++p) {
    out_global[g++] = static_cast<float>(st.decks[p].remaining()) / kPileInitSizes[p];
  }

  // [44..78]: Publicly deducible unseen-pool statistics (5 piles * 7 = 35 floats)
  bool seen[kNumCards];
  std::memset(seen, 0, sizeof(seen));
  for (int p = 0; p < kNumPiles; ++p) {
    for (int s = 0; s < kPileSlots[p]; ++s) {
      int8_t cid = st.decks[p].face_up[s];
      if (cid >= 0) seen[cid] = true;
    }
  }
  for (int pi = 0; pi < N; ++pi) {
    const PlayerState& pl = st.players[pi];
    for (uint8_t i = 0; i < pl.purchased_len; ++i) seen[pl.purchased[i]] = true;
    for (uint8_t i = 0; i < pl.evolved_len; ++i) seen[pl.evolved[i]] = true;
    for (uint8_t j = 0; j < pl.reserved_len; ++j) {
      if (pi == viewer_idx || !pl.is_blind_reserved_slot(j)) {
        seen[pl.reserved[j]] = true;
      }
    }
  }
  int unseen_cnt[kNumPiles] = {0, 0, 0, 0, 0};
  int unseen_col[kNumPiles][5] = {};
  int unseen_pts[kNumPiles] = {0, 0, 0, 0, 0};
  for (int c = 0; c < kNumCards; ++c) {
    if (seen[c]) continue;
    const CardDef& cd = kCards[c];
    int p = cd.pile;
    unseen_cnt[p] += 1;
    unseen_col[p][cd.bonus_color] += 1;
    unseen_pts[p] += cd.points;
  }
  for (int p = 0; p < kNumPiles; ++p) {
    out_global[g++] = static_cast<float>(unseen_cnt[p]) / kPileInitSizes[p];
    float denom = unseen_cnt[p] > 0 ? static_cast<float>(unseen_cnt[p]) : 1.0f;
    for (int col = 0; col < 5; ++col) {
      out_global[g++] = static_cast<float>(unseen_col[p][col]) / denom;
    }
    out_global[g++] = (static_cast<float>(unseen_pts[p]) / denom) / 5.0f;
  }
  assert(g == kSeatBlockOffset);

  // [79..174]: 4 relative-seat player blocks (4 * 24 = 96 floats)
  for (int r = 0; r < kMaxSeats; ++r) {
    if (r >= N) {
      g += kSeatBlockStride;  // already zeroed -> seat_active == 0.0f
      continue;
    }
    const PlayerState& pl = rel_pl[r];
    int max_other = 0;
    for (int o = 0; o < N; ++o) {
      if (o != r && rel_pl[o].points > max_other) max_other = rel_pl[o].points;
    }
    int base = g;
    out_global[g++] = 1.0f;  // [base+0]: seat_active
    out_global[g++] = static_cast<float>(pl.points) / 18.0f;
    out_global[g++] = (pl.points >= 14) ? 1.0f : 0.0f;
    out_global[g++] = (pl.points >= 16) ? 1.0f : 0.0f;
    out_global[g++] = (pl.points >= 18) ? 1.0f : 0.0f;
    for (int c = 0; c < 5; ++c) out_global[g++] = static_cast<float>(pl.bonuses[c]) / 6.0f;
    for (int t = 0; t < 6; ++t) out_global[g++] = static_cast<float>(pl.tokens[t]) / 5.0f;
    out_global[g++] = static_cast<float>(pl.tokens_total()) / 10.0f;
    out_global[g++] = static_cast<float>(pl.reserved_len) / 3.0f;
    out_global[g++] = static_cast<float>(seat_blind_cnt[r]) / 3.0f;
    out_global[g++] = static_cast<float>(pl.evolved_len) / 10.0f;
    out_global[g++] = static_cast<float>(pl.total_owned_count()) / 20.0f;
    out_global[g++] = static_cast<float>(seat_max_buy_vp[r]) / 5.0f;
    out_global[g++] = static_cast<float>(seat_max_evo_vp[r]) / 4.0f;
    out_global[g++] = static_cast<float>(pl.points - max_other) / 18.0f;
    assert(g - base == kSeatBlockStride);
    (void)base;
  }

  // [175]: active seats still remaining after viewer in current round / 3.0 (1)
  int rem_after_me = (N - 1) - my_round_pos;
  out_global[g++] = static_cast<float>(rem_after_me) / 3.0f;
  assert(g == kGlobalDim);

  // ---------------- Per-card entity features (26 * 58) ----------------
  auto player_can_evo_card = [&](const PlayerState& pl, int8_t cid, bool& out_lethal) -> bool {
    const CardDef& c = kCards[cid];
    if (c.kind != kKindNormal) return false;
    bool ready = false;
    for (uint8_t i = 0; i < pl.purchased_len; ++i) {
      const CardDef& owned = kCards[pl.purchased[i]];
      if (!owned.can_evolve || owned.evolves_to_species != c.species_idx) continue;
      if (pl.meets_evo_cost(owned.evo_cost)) {
        ready = true;
        int nv = static_cast<int>(c.points) - static_cast<int>(owned.points);
        if (pl.points + nv >= kWinThreshold) out_lethal = true;
      }
    }
    return ready;
  };

  auto encode_card_slot = [&](int slot, int8_t cid, int group_id, int owner_rel,
                              bool is_opp_blind, bool can_my_evolve_into) {
    float* f = out_cards + slot * kCardFeatDim;
    if (cid < 0) return;
    const CardDef& c = kCards[cid];
    f[0] = 1.0f;
    f[1 + group_id] = 1.0f;          // [1..8]
    f[9 + (c.stage - 1)] = 1.0f;     // [9..11]: stage is ALWAYS public (even for blind reserve!)
    if (owner_rel >= 0 && owner_rel < kMaxSeats) {
      f[12 + owner_rel] = 1.0f;      // [12..15]: relative seat owner (0..3; all-zero for board cards!)
    }
    if (is_opp_blind) return;        // Hard zero on all secret card attributes [16..57]!

    // [16..21]: raw cost
    for (int t = 0; t < 6; ++t) f[16 + t] = static_cast<float>(c.cost[t]) / 7.0f;
    // [22..27]: my net cost after my bonuses
    for (int col = 0; col < 5; ++col) {
      int net = c.cost[col] - me.bonuses[col];
      f[22 + col] = static_cast<float>(net > 0 ? net : 0) / 7.0f;
    }
    f[27] = static_cast<float>(c.cost[5]) / 7.0f;

    // [28..32]: my affordability
    bool my_can_access = (owner_rel < 0 || owner_rel == 0);
    if (my_can_access) {
      int my_def = effective_deficit(me, cid);
      f[28] = std::min(1.5f, static_cast<float>(my_def) / 7.0f);
      f[29] = (my_def == 0) ? 1.0f : 0.0f;
      f[30] = (my_def <= 1) ? 1.0f : 0.0f;
      f[31] = (my_def <= 2) ? 1.0f : 0.0f;
      f[32] = (my_def <= 3) ? 1.0f : 0.0f;
    } else {
      f[28] = 1.5f;
    }

    // [33..36]: best accessible opponent affordability & lethal buy threat
    int best_opp_def = 99;
    bool any_opp_lethal = false;
    bool any_opp_evo_ready = false;
    bool any_opp_evo_lethal = false;

    for (int r = 1; r < N; ++r) {
      bool opp_can_buy = (owner_rel < 0 || owner_rel == r);
      if (!opp_can_buy) continue;
      int def = effective_deficit(rel_pl[r], cid);
      if (def < best_opp_def) best_opp_def = def;
      if (def == 0 && rel_pl[r].points + c.points >= kWinThreshold) {
        any_opp_lethal = true;
      }
      bool opp_evo_allowed = (group_id < 3) || (owner_rel == r && st.evolve_from_reserved);
      bool ev_ready = false;
      if (opp_evo_allowed) {
        ev_ready = player_can_evo_card(rel_pl[r], cid, any_opp_evo_lethal);
        if (ev_ready) any_opp_evo_ready = true;
      }
      // [54..57]: per-seat immediate threat (can buy or evolve this card right now!)
      if (def == 0 || ev_ready) {
        f[54 + r] = 1.0f;
      }
    }
    if (best_opp_def < 99) {
      f[33] = std::min(1.5f, static_cast<float>(best_opp_def) / 7.0f);
      f[34] = (best_opp_def == 0) ? 1.0f : 0.0f;
      f[35] = (best_opp_def <= 1) ? 1.0f : 0.0f;
      f[36] = any_opp_lethal ? 1.0f : 0.0f;
    } else {
      f[33] = 1.5f;
    }

    // [37..44]: intrinsic card value
    f[37] = static_cast<float>(c.points) / 5.0f;
    f[38 + c.bonus_color] = 1.0f;
    f[43] = static_cast<float>(c.bonus_amount) / 2.0f;
    f[44] = c.can_evolve ? 1.0f : 0.0f;

    // [45..48]: my evolution target cross-features
    bool my_evo_ready = false;
    if (can_my_evolve_into && c.kind == kKindNormal) {
      int best_missing = 99;
      int best_net_vp = 0;
      bool is_target = false;
      for (uint8_t i = 0; i < me.purchased_len; ++i) {
        const CardDef& owned = kCards[me.purchased[i]];
        if (!owned.can_evolve || owned.evolves_to_species != c.species_idx) continue;
        is_target = true;
        int miss = 0;
        for (int col = 0; col < 5; ++col) {
          int gap = owned.evo_cost[col] - me.bonuses[col];
          if (gap > 0) miss += gap;
        }
        int nv = static_cast<int>(c.points) - static_cast<int>(owned.points);
        if (miss < best_missing || (miss == best_missing && nv > best_net_vp)) {
          best_missing = miss;
          best_net_vp = nv;
        }
      }
      if (is_target) {
        f[45] = 1.0f;
        f[46] = (best_missing == 0) ? 1.0f : 0.0f;
        my_evo_ready = (best_missing == 0);
        f[47] = static_cast<float>(best_net_vp) / 4.0f;
        f[48] = static_cast<float>(best_missing) / 4.0f;
      } else {
        f[48] = 1.0f;
      }
    } else {
      f[48] = 1.0f;
    }
    if (my_can_access && (f[29] > 0.5f || my_evo_ready)) {
      f[54] = 1.0f;  // r=0 immediate access flag
    }

    // [49..50]: opponent evolution ready / lethal threat on this card
    f[49] = any_opp_evo_ready ? 1.0f : 0.0f;
    f[50] = any_opp_evo_lethal ? 1.0f : 0.0f;

    // [51..53]: my bonus-unlock & same-turn Buy->Evolve combo signals
    if (my_can_access) {
      float helps_evo = 0.0f;
      float instant_evo = 0.0f;
      for (uint8_t i = 0; i < me.purchased_len; ++i) {
        const CardDef& owned = kCards[me.purchased[i]];
        if (!owned.can_evolve) continue;
        int gap = owned.evo_cost[c.bonus_color] - me.bonuses[c.bonus_color];
        if (gap <= 0) continue;
        if (gap <= c.bonus_amount) {
          bool all_met = true;
          for (int col = 0; col < 5; ++col) {
            int b = me.bonuses[col] + (col == c.bonus_color ? c.bonus_amount : 0);
            if (b < owned.evo_cost[col]) {
              all_met = false;
              break;
            }
          }
          if (all_met) {
            helps_evo = 1.0f;
            if (c.species_idx != owned.evolves_to_species &&
                seat_vis_species[0][owned.evolves_to_species] >= 0) {
              instant_evo = 1.0f;
            }
          } else {
            helps_evo = std::max(helps_evo, 0.5f);
          }
        } else {
          helps_evo = std::max(helps_evo, 0.5f);
        }
      }
      if (c.can_evolve && seat_vis_species[0][c.evolves_to_species] >= 0) {
        bool self_met = true;
        for (int col = 0; col < 5; ++col) {
          int b = me.bonuses[col] + (col == c.bonus_color ? c.bonus_amount : 0);
          if (b < c.evo_cost[col]) {
            self_met = false;
            break;
          }
        }
        if (self_met) instant_evo = 1.0f;
      }
      f[51] = helps_evo;
      f[52] = instant_evo;
      f[53] = (c.can_evolve && seat_vis_species[0][c.evolves_to_species] >= 0) ? 1.0f : 0.0f;
    }
  };

  // Board slots 0..13
  for (int bslot = 0; bslot < 14; ++bslot) {
    int p = kBoardSlotPile[bslot];
    int s = kBoardSlotIdx[bslot];
    encode_card_slot(bslot, st.decks[p].face_up[s], p, -1, false, p < 3);
  }
  // Relative seat reserved slots: r=0 -> 14..16, r=1 -> 17..19, r=2 -> 20..22, r=3 -> 23..25
  for (int r = 0; r < N; ++r) {
    const PlayerState& pl = rel_pl[r];
    int base_slot = 14 + r * 3;
    for (uint8_t j = 0; j < pl.reserved_len; ++j) {
      bool is_blind = (r != 0) && pl.is_blind_reserved_slot(j);
      int group_id = (r == 0) ? 5 : (is_blind ? 7 : 6);
      bool can_my_evo = (r == 0) && st.evolve_from_reserved;
      encode_card_slot(base_slot + j, pl.reserved[j], group_id, r, is_blind, can_my_evo);
    }
  }
}

// Backwards-compatible alias
inline void encode_obs_2p(
    const RLState& rs,
    int viewer_idx,
    float out_global[kGlobalDim],
    float out_cards[kNumCardSlots * kCardFeatDim]) {
  encode_obs(rs, viewer_idx, out_global, out_cards);
}

}  // namespace pokezero
