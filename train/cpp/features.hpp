// Strict fair information-set feature encoder for 2-player Splendor: Pokémon.
// Invariant: NEVER reads draw_pile contents, rng_seed, or opponent blind-reserved identities.
#pragma once

#include <algorithm>
#include <cassert>
#include <cmath>
#include <cstdint>
#include <cstring>

#include "action_map.hpp"

namespace pokezero {

constexpr int kGlobalDim = 112;
constexpr int kNumCardSlots = 20;  // 0..13 board, 14..16 my_res, 17..19 opp_res
constexpr int kCardFeatDim = 50;
constexpr int kCardSlotGroups = 8; // 0..4 board piles, 5 my_res, 6 opp_open_res, 7 opp_blind_res

inline constexpr float kPileInitSizes[5] = {35.0f, 30.0f, 15.0f, 5.0f, 5.0f};

// Helper: compute effective PlayerState tokens accounting for pending_discard (if viewer == current_player).
inline PlayerState effective_player_view(const RLState& rs, int player_idx) {
  PlayerState p = rs.gs.players[player_idx];
  if (rs.gs.awaiting_discard && player_idx == rs.gs.current_player && rs.pending_discard_count > 0) {
    for (int t = 0; t < 6; ++t) {
      p.tokens[t] = static_cast<int8_t>(p.tokens[t] - rs.pending_discard[t]);
    }
  }
  return p;
}

inline void encode_obs_2p(
    const RLState& rs,
    int viewer_idx,
    float out_global[kGlobalDim],
    float out_cards[kNumCardSlots * kCardFeatDim]) {
  const GameState& st = rs.gs;
  assert(st.num_players == 2);
  const int opp_idx = 1 - viewer_idx;

  std::memset(out_global, 0, sizeof(float) * kGlobalDim);
  std::memset(out_cards, 0, sizeof(float) * kNumCardSlots * kCardFeatDim);

  const PlayerState me = effective_player_view(rs, viewer_idx);
  const PlayerState opp = st.players[opp_idx];

  // Track publicly visible board species & my-accessible species (board + my reserved).
  int8_t board_species_max_pts[kNumSpecies];
  int8_t my_vis_species_max_pts[kNumSpecies];
  int8_t opp_vis_species_max_pts[kNumSpecies];
  std::memset(board_species_max_pts, -1, sizeof(board_species_max_pts));
  std::memset(my_vis_species_max_pts, -1, sizeof(my_vis_species_max_pts));
  std::memset(opp_vis_species_max_pts, -1, sizeof(opp_vis_species_max_pts));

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
  std::memcpy(my_vis_species_max_pts, board_species_max_pts, sizeof(board_species_max_pts));
  std::memcpy(opp_vis_species_max_pts, board_species_max_pts, sizeof(board_species_max_pts));
  if (st.evolve_from_reserved) {
    for (uint8_t j = 0; j < me.reserved_len; ++j) {
      const CardDef& c = kCards[me.reserved[j]];
      if (c.kind == kKindNormal && c.points > my_vis_species_max_pts[c.species_idx]) {
        my_vis_species_max_pts[c.species_idx] = c.points;
      }
    }
    for (uint8_t j = 0; j < opp.reserved_len; ++j) {
      if (opp.is_blind_reserved_slot(j)) continue;
      const CardDef& c = kCards[opp.reserved[j]];
      if (c.kind == kKindNormal && c.points > opp_vis_species_max_pts[c.species_idx]) {
        opp_vis_species_max_pts[c.species_idx] = c.points;
      }
    }
  }

  // Compute immediate buy/evolve bursts (strictly from public info + own hand).
  int my_max_buy_vp = 0;
  int opp_max_buy_vp = 0;
  for (int bslot = 0; bslot < 14; ++bslot) {
    int8_t cid = st.decks[kBoardSlotPile[bslot]].face_up[kBoardSlotIdx[bslot]];
    if (cid < 0) continue;
    int pts = kCards[cid].points;
    if (can_afford(me, cid) && pts > my_max_buy_vp) my_max_buy_vp = pts;
    if (can_afford(opp, cid) && pts > opp_max_buy_vp) opp_max_buy_vp = pts;
  }
  for (uint8_t j = 0; j < me.reserved_len; ++j) {
    int8_t cid = me.reserved[j];
    if (can_afford(me, cid) && kCards[cid].points > my_max_buy_vp) {
      my_max_buy_vp = kCards[cid].points;
    }
  }
  for (uint8_t j = 0; j < opp.reserved_len; ++j) {
    if (opp.is_blind_reserved_slot(j)) continue;
    int8_t cid = opp.reserved[j];
    if (can_afford(opp, cid) && kCards[cid].points > opp_max_buy_vp) {
      opp_max_buy_vp = kCards[cid].points;
    }
  }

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
  const int my_max_evo_vp = max_evo_gain(me, my_vis_species_max_pts);
  const int opp_max_evo_vp = max_evo_gain(opp, opp_vis_species_max_pts);

  // ---------------- Global features (112 floats) ----------------
  int g = 0;
  // [0..2]: phase one-hot
  if (st.awaiting_discard) {
    out_global[1] = 1.0f;
  } else if (st.awaiting_evolve) {
    out_global[2] = 1.0f;
  } else {
    out_global[0] = 1.0f;
  }
  g = 3;
  // [3]: remaining discards
  out_global[g++] = static_cast<float>(rs.remaining_discards()) / 3.0f;
  // [4..9]: pending discard
  for (int t = 0; t < 6; ++t) {
    out_global[g++] = static_cast<float>(rs.pending_discard[t]) / 3.0f;
  }
  // [10..14]: turn & round metadata
  out_global[g++] = std::min(2.0f, static_cast<float>(st.turn_number) / 80.0f);
  out_global[g++] = static_cast<float>(st.turn_number - st.last_progress_turn) / 100.0f;
  out_global[g++] = (st.end_triggered_by >= 0) ? 1.0f : 0.0f;
  out_global[g++] = (viewer_idx != st.round_start_index) ? 1.0f : 0.0f;
  out_global[g++] = st.evolve_from_reserved ? 1.0f : 0.0f;
  // [15..20]: bank supply
  for (int t = 0; t < 6; ++t) {
    out_global[g++] = static_cast<float>(st.token_pool[t]) / 5.0f;
  }
  // [21..25]: take-2 available flags
  for (int c = 0; c < 5; ++c) {
    out_global[g++] = (st.token_pool[c] >= kTakeTwoMinPile) ? 1.0f : 0.0f;
  }
  // [26..30]: exact public drawPile remaining counts (NOT unseen pool!)
  for (int p = 0; p < kNumPiles; ++p) {
    out_global[g++] = static_cast<float>(st.decks[p].remaining()) / kPileInitSizes[p];
  }
  // [31..33]: opponent blind-reserved counts per normal tier (publicly observable)
  int opp_blind_tier[3] = {0, 0, 0};
  for (uint8_t j = 0; j < opp.reserved_len; ++j) {
    if (opp.is_blind_reserved_slot(j)) {
      int pile = kCards[opp.reserved[j]].pile;
      if (pile >= 0 && pile < 3) opp_blind_tier[pile] += 1;
    }
  }
  for (int p = 0; p < 3; ++p) {
    out_global[g++] = static_cast<float>(opp_blind_tier[p]) / 3.0f;
  }

  auto write_player_block = [&](const PlayerState& pl, int max_buy_vp, int max_evo_vp) {
    out_global[g++] = static_cast<float>(pl.points) / 18.0f;
    out_global[g++] = (pl.points >= 14) ? 1.0f : 0.0f;
    out_global[g++] = (pl.points >= 16) ? 1.0f : 0.0f;
    out_global[g++] = (pl.points >= 18) ? 1.0f : 0.0f;
    for (int c = 0; c < 5; ++c) out_global[g++] = static_cast<float>(pl.bonuses[c]) / 6.0f;
    for (int t = 0; t < 6; ++t) out_global[g++] = static_cast<float>(pl.tokens[t]) / 5.0f;
    out_global[g++] = static_cast<float>(pl.tokens_total()) / 10.0f;
    out_global[g++] = static_cast<float>(pl.reserved_len) / 3.0f;
    out_global[g++] = static_cast<float>(pl.evolved_len) / 10.0f;
    out_global[g++] = static_cast<float>(pl.total_owned_count()) / 20.0f;
    out_global[g++] = static_cast<float>(max_buy_vp) / 5.0f;
    out_global[g++] = static_cast<float>(max_evo_vp) / 4.0f;
  };
  // [34..54]: Me (21)
  write_player_block(me, my_max_buy_vp, my_max_evo_vp);
  // [55..75]: Opp (21)
  write_player_block(opp, opp_max_buy_vp, opp_max_evo_vp);
  // [76]: point delta
  out_global[g++] = static_cast<float>(me.points - opp.points) / 18.0f;

  // [77..111]: Publicly deducible unseen-pool statistics (5 piles * 7 = 35 floats).
  // Unseen pool = 90 cards minus (faceUp, all purchased, all evolved, my reserved, opp open reserved).
  bool seen[kNumCards];
  std::memset(seen, 0, sizeof(seen));
  for (int p = 0; p < kNumPiles; ++p) {
    for (int s = 0; s < kPileSlots[p]; ++s) {
      int8_t cid = st.decks[p].face_up[s];
      if (cid >= 0) seen[cid] = true;
    }
  }
  for (int pi = 0; pi < 2; ++pi) {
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
  assert(g == kGlobalDim);

  // ---------------- Per-card entity features (20 * 50) ----------------
  auto encode_card_slot = [&](int slot, int8_t cid, int group_id, bool is_opp_blind,
                              bool can_opp_access, bool can_my_evolve_into) {
    float* f = out_cards + slot * kCardFeatDim;
    if (cid < 0) return;
    const CardDef& c = kCards[cid];
    f[0] = 1.0f;
    f[1 + group_id] = 1.0f;          // [1..8]
    f[9 + (c.stage - 1)] = 1.0f;     // [9..11] stage is always public (even for blind reserve)
    if (is_opp_blind) return;        // Hard zero on all secret attributes!

    // [12..17]: raw cost
    for (int t = 0; t < 6; ++t) f[12 + t] = static_cast<float>(c.cost[t]) / 7.0f;
    // [18..23]: my net cost after my bonuses
    for (int col = 0; col < 5; ++col) {
      int net = c.cost[col] - me.bonuses[col];
      f[18 + col] = static_cast<float>(net > 0 ? net : 0) / 7.0f;
    }
    f[23] = static_cast<float>(c.cost[5]) / 7.0f;

    // [24..28]: my affordability (note: if opp_open_res, me cannot buy it directly, still encode deficit = 1.0)
    if (group_id != 6) {
      int my_def = effective_deficit(me, cid);
      f[24] = std::min(1.5f, static_cast<float>(my_def) / 7.0f);
      f[25] = (my_def == 0) ? 1.0f : 0.0f;
      f[26] = (my_def <= 1) ? 1.0f : 0.0f;
      f[27] = (my_def <= 2) ? 1.0f : 0.0f;
      f[28] = (my_def <= 3) ? 1.0f : 0.0f;
    } else {
      f[24] = 1.5f;
    }

    // [29..32]: opponent affordability & lethal threat
    if (can_opp_access) {
      int opp_def = effective_deficit(opp, cid);
      f[29] = std::min(1.5f, static_cast<float>(opp_def) / 7.0f);
      f[30] = (opp_def == 0) ? 1.0f : 0.0f;
      f[31] = (opp_def <= 1) ? 1.0f : 0.0f;
      f[32] = (opp_def == 0 && opp.points + c.points >= kWinThreshold) ? 1.0f : 0.0f;
    } else {
      f[29] = 1.5f;
    }

    // [33..40]: intrinsic card value
    f[33] = static_cast<float>(c.points) / 5.0f;
    f[34 + c.bonus_color] = 1.0f;
    f[39] = static_cast<float>(c.bonus_amount) / 2.0f;
    f[40] = c.can_evolve ? 1.0f : 0.0f;

    // [41..44]: my evolution target cross-features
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
        f[41] = 1.0f;
        f[42] = (best_missing == 0) ? 1.0f : 0.0f;
        f[43] = static_cast<float>(best_net_vp) / 4.0f;
        f[44] = static_cast<float>(best_missing) / 4.0f;
      } else {
        f[44] = 1.0f;
      }
    } else {
      f[44] = 1.0f;
    }

    // [45..46]: opponent evolution ready / lethal threat on this card
    bool opp_can_evo_into = (group_id < 3) || (group_id == 6 && st.evolve_from_reserved);
    if (opp_can_evo_into && c.kind == kKindNormal) {
      for (uint8_t i = 0; i < opp.purchased_len; ++i) {
        const CardDef& owned = kCards[opp.purchased[i]];
        if (!owned.can_evolve || owned.evolves_to_species != c.species_idx) continue;
        if (opp.meets_evo_cost(owned.evo_cost)) {
          f[45] = 1.0f;
          int nv = static_cast<int>(c.points) - static_cast<int>(owned.points);
          if (opp.points + nv >= kWinThreshold) f[46] = 1.0f;
        }
      }
    }

    // [47..49]: my bonus-unlock & same-turn Buy->Evolve combo signals
    if (group_id != 6) {
      float helps_evo = 0.0f;
      float instant_evo = 0.0f;
      for (uint8_t i = 0; i < me.purchased_len; ++i) {
        const CardDef& owned = kCards[me.purchased[i]];
        if (!owned.can_evolve) continue;
        int gap = owned.evo_cost[c.bonus_color] - me.bonuses[c.bonus_color];
        if (gap <= 0) continue;
        if (gap <= c.bonus_amount) {
          // Verify all other evo colors are already satisfied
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
                my_vis_species_max_pts[owned.evolves_to_species] >= 0) {
              instant_evo = 1.0f;
            }
          } else {
            helps_evo = std::max(helps_evo, 0.5f);
          }
        } else {
          helps_evo = std::max(helps_evo, 0.5f);
        }
      }
      // Also check if buying THIS card lets THIS card itself immediately evolve!
      if (c.can_evolve && my_vis_species_max_pts[c.evolves_to_species] >= 0) {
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
      f[47] = helps_evo;
      f[48] = instant_evo;
      f[49] = (c.can_evolve && my_vis_species_max_pts[c.evolves_to_species] >= 0) ? 1.0f : 0.0f;
    }
  };

  // Board slots 0..13
  for (int bslot = 0; bslot < 14; ++bslot) {
    int p = kBoardSlotPile[bslot];
    int s = kBoardSlotIdx[bslot];
    encode_card_slot(bslot, st.decks[p].face_up[s], p, false, true, p < 3);
  }
  // My reserved slots 14..16
  for (uint8_t j = 0; j < me.reserved_len; ++j) {
    encode_card_slot(14 + j, me.reserved[j], 5, false, false, st.evolve_from_reserved);
  }
  // Opponent reserved slots 17..19
  for (uint8_t j = 0; j < opp.reserved_len; ++j) {
    bool is_blind = opp.is_blind_reserved_slot(j);
    encode_card_slot(17 + j, opp.reserved[j], is_blind ? 7 : 6, is_blind, !is_blind, false);
  }
}

}  // namespace pokezero
