// Lossless 80-slot RL action space mapping (0..79) + multi-step arbitrary discard wrapper.
#pragma once

#include <array>
#include <cstdint>
#include <stdexcept>

#include "engine.hpp"

namespace pokezero {

constexpr int kNumActions = 80;

// Action index layout:
//  0..13 : Buy board slot (tier1[0..3], tier2[0..3], tier3[0..3], rare[0], legendary[0])
// 14..16 : Buy own reserved slot [0..2]
// 17..28 : Reserve board slot (tier1[0..3], tier2[0..3], tier3[0..3])
// 29..31 : Reserve blind from deck (stage 1..3)
// 32..41 : TakeThree (10 triples)
// 42..51 : TakeThree (10 pairs)
// 52..56 : TakeThree (5 singles)
// 57..61 : TakeTwo (5 colors)
// 62..67 : DiscardOne (5 colors + master; repeated 1..3x during awaitingDiscard)
// 68..75 : Evolve into board slot (tier2[0..3], tier3[0..3])
// 76..78 : Evolve into own reserved slot [0..2]
// 79     : EndTurn (decline free evolution)

inline constexpr int kBoardSlotPile[14] = {0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 4};
inline constexpr int kBoardSlotIdx[14] = {0, 1, 2, 3, 0, 1, 2, 3, 0, 1, 2, 3, 0, 0};

struct TakeSubsetDef {
  uint8_t count;
  int8_t colors[3];
};

inline constexpr std::array<TakeSubsetDef, 25> kTakeSubsets = {{
    // 10 triples (32..41)
    {3, {0, 1, 2}}, {3, {0, 1, 3}}, {3, {0, 1, 4}}, {3, {0, 2, 3}}, {3, {0, 2, 4}},
    {3, {0, 3, 4}}, {3, {1, 2, 3}}, {3, {1, 2, 4}}, {3, {1, 3, 4}}, {3, {2, 3, 4}},
    // 10 pairs (42..51)
    {2, {0, 1, -1}}, {2, {0, 2, -1}}, {2, {0, 3, -1}}, {2, {0, 4, -1}}, {2, {1, 2, -1}},
    {2, {1, 3, -1}}, {2, {1, 4, -1}}, {2, {2, 3, -1}}, {2, {2, 4, -1}}, {2, {3, 4, -1}},
    // 5 singles (52..56)
    {1, {0, -1, -1}}, {1, {1, -1, -1}}, {1, {2, -1, -1}}, {1, {3, -1, -1}}, {1, {4, -1, -1}},
}};

struct RLState {
  GameState gs;
  int8_t pending_discard[6] = {0, 0, 0, 0, 0, 0};
  uint8_t pending_discard_count = 0;

  static RLState from_game(const GameState& g) {
    RLState rs{};
    rs.gs = g;
    return rs;
  }

  int remaining_discards() const {
    if (!gs.awaiting_discard) return 0;
    int excess = gs.players[gs.current_player].tokens_total() - kHandLimit;
    return excess - static_cast<int>(pending_discard_count);
  }
};

inline int find_evolve_source_card(const PlayerState& me, int target_card_idx) {
  const CardDef& dst = kCards[target_card_idx];
  if (dst.kind != kKindNormal) return -1;
  for (uint8_t i = 0; i < me.purchased_len; ++i) {
    int8_t fid = me.purchased[i];
    const CardDef& src = kCards[fid];
    if (src.can_evolve && src.evolves_to_species == dst.species_idx &&
        me.meets_evo_cost(src.evo_cost)) {
      return fid;
    }
  }
  return -1;
}

inline int legal_rl_mask(const RLState& rs, uint8_t out_mask[kNumActions]) {
  for (int i = 0; i < kNumActions; ++i) out_mask[i] = 0;
  const GameState& st = rs.gs;
  if (st.is_game_over) return 0;

  const PlayerState& me = st.players[st.current_player];
  int count = 0;

  if (st.awaiting_discard) {
    for (int t = 0; t < 6; ++t) {
      if (me.tokens[t] - rs.pending_discard[t] > 0) {
        out_mask[62 + t] = 1;
        ++count;
      }
    }
    return count;
  }

  if (st.awaiting_evolve) {
    for (int bslot = 4; bslot < 12; ++bslot) {
      int8_t cid = st.decks[kBoardSlotPile[bslot]].face_up[kBoardSlotIdx[bslot]];
      if (cid >= 0 && find_evolve_source_card(me, cid) >= 0) {
        out_mask[68 + (bslot - 4)] = 1;
        ++count;
      }
    }
    if (st.evolve_from_reserved) {
      for (uint8_t j = 0; j < me.reserved_len; ++j) {
        if (find_evolve_source_card(me, me.reserved[j]) >= 0) {
          out_mask[76 + j] = 1;
          ++count;
        }
      }
    }
    out_mask[79] = 1;
    ++count;
    return count;
  }

  // Buy board (0..13)
  for (int bslot = 0; bslot < 14; ++bslot) {
    int8_t cid = st.decks[kBoardSlotPile[bslot]].face_up[kBoardSlotIdx[bslot]];
    if (cid >= 0 && can_afford(me, cid)) {
      out_mask[bslot] = 1;
      ++count;
    }
  }
  // Buy reserved (14..16)
  for (uint8_t j = 0; j < me.reserved_len; ++j) {
    if (can_afford(me, me.reserved[j])) {
      out_mask[14 + j] = 1;
      ++count;
    }
  }
  // Reserve board (17..28) & deck (29..31)
  if (me.reserved_len < kMaxReserved) {
    for (int bslot = 0; bslot < 12; ++bslot) {
      int8_t cid = st.decks[kBoardSlotPile[bslot]].face_up[kBoardSlotIdx[bslot]];
      if (cid >= 0) {
        out_mask[17 + bslot] = 1;
        ++count;
      }
    }
    for (int p = 0; p < 3; ++p) {
      if (!st.decks[p].empty_draw()) {
        out_mask[29 + p] = 1;
        ++count;
      }
    }
  }
  // TakeThree subsets (32..56)
  for (int k = 0; k < 25; ++k) {
    const auto& sub = kTakeSubsets[k];
    bool ok = true;
    for (int i = 0; i < sub.count; ++i) {
      if (st.token_pool[sub.colors[i]] <= 0) {
        ok = false;
        break;
      }
    }
    if (ok) {
      out_mask[32 + k] = 1;
      ++count;
    }
  }
  // TakeTwo (57..61)
  for (int c = 0; c < 5; ++c) {
    if (st.token_pool[c] >= kTakeTwoMinPile) {
      out_mask[57 + c] = 1;
      ++count;
    }
  }
  return count;
}

inline EngineAction decode_rl_action_to_engine(const RLState& rs, int act_id) {
  const GameState& st = rs.gs;
  const PlayerState& me = st.players[st.current_player];
  EngineAction a{};

  if (act_id >= 0 && act_id < 14) {
    int8_t cid = st.decks[kBoardSlotPile[act_id]].face_up[kBoardSlotIdx[act_id]];
    if (cid < 0) throw std::runtime_error("Empty board slot for Buy");
    a.type = kActBuyBoard;
    a.card_idx = cid;
    compute_payment(me, a.card_idx, a.vals);
    return a;
  }
  if (act_id >= 14 && act_id < 17) {
    int slot = act_id - 14;
    if (slot >= me.reserved_len || me.reserved[slot] < 0) {
      throw std::runtime_error("Empty reserved slot for Buy");
    }
    a.type = kActBuyReserved;
    a.card_idx = me.reserved[slot];
    compute_payment(me, a.card_idx, a.vals);
    return a;
  }
  if (act_id >= 17 && act_id < 29) {
    int bslot = act_id - 17;
    int8_t cid = st.decks[kBoardSlotPile[bslot]].face_up[kBoardSlotIdx[bslot]];
    if (cid < 0) throw std::runtime_error("Empty board slot for Reserve");
    a.type = kActReserveBoard;
    a.card_idx = cid;
    return a;
  }
  if (act_id >= 29 && act_id < 32) {
    a.type = kActReserveDeck;
    a.param = static_cast<int8_t>((act_id - 29) + 1);
    return a;
  }
  if (act_id >= 32 && act_id < 57) {
    const auto& sub = kTakeSubsets[act_id - 32];
    a.type = kActTakeThree;
    a.param = static_cast<int8_t>(sub.count);
    for (int i = 0; i < sub.count; ++i) a.vals[i] = sub.colors[i];
    return a;
  }
  if (act_id >= 57 && act_id < 62) {
    a.type = kActTakeTwo;
    a.param = static_cast<int8_t>(act_id - 57);
    return a;
  }
  if (act_id >= 68 && act_id < 76) {
    int bslot = (act_id - 68) + 4;
    int8_t target_id = st.decks[kBoardSlotPile[bslot]].face_up[kBoardSlotIdx[bslot]];
    if (target_id < 0) throw std::runtime_error("Empty board slot for Evolve");
    int fid = find_evolve_source_card(me, target_id);
    if (fid < 0) throw std::runtime_error("No valid evolve source for board slot");
    a.type = kActEvolve;
    a.card_idx = target_id;
    a.from_card_idx = static_cast<int8_t>(fid);
    return a;
  }
  if (act_id >= 76 && act_id < 79) {
    int slot = act_id - 76;
    if (slot >= me.reserved_len || me.reserved[slot] < 0) {
      throw std::runtime_error("Empty reserved slot for Evolve");
    }
    int8_t target_id = me.reserved[slot];
    int fid = find_evolve_source_card(me, target_id);
    if (fid < 0) throw std::runtime_error("No valid evolve source for reserved slot");
    a.type = kActEvolve;
    a.card_idx = target_id;
    a.from_card_idx = static_cast<int8_t>(fid);
    return a;
  }
  if (act_id == 79) {
    a.type = kActEndTurn;
    return a;
  }
  throw std::invalid_argument("Invalid non-discard RL action id");
}

// Encodes any non-discard EngineAction to its RL action id (0..79). Returns -1 for DiscardAction.
inline int encode_engine_action_to_rl(const GameState& st, const EngineAction& a) {
  const PlayerState& me = st.players[st.current_player];
  switch (a.type) {
    case kActBuyBoard: {
      int p = -1, s = -1;
      if (!find_face_up(st, a.card_idx, p, s)) return -1;
      return kPileSlotOffsets[p] + s;
    }
    case kActBuyReserved: {
      for (uint8_t j = 0; j < me.reserved_len; ++j) {
        if (me.reserved[j] == a.card_idx) return 14 + j;
      }
      return -1;
    }
    case kActReserveBoard: {
      int p = -1, s = -1;
      if (!find_face_up(st, a.card_idx, p, s) || p >= 3) return -1;
      return 17 + kPileSlotOffsets[p] + s;
    }
    case kActReserveDeck:
      return 29 + (a.param - 1);
    case kActTakeThree: {
      // Sort colors ascending to match kTakeSubsets canonical order
      int8_t cs[3] = {a.vals[0], a.vals[1], a.vals[2]};
      if (a.param >= 2 && cs[0] > cs[1]) std::swap(cs[0], cs[1]);
      if (a.param == 3) {
        if (cs[1] > cs[2]) std::swap(cs[1], cs[2]);
        if (cs[0] > cs[1]) std::swap(cs[0], cs[1]);
      }
      for (int k = 0; k < 25; ++k) {
        if (kTakeSubsets[k].count != a.param) continue;
        bool eq = true;
        for (int i = 0; i < a.param; ++i) {
          if (kTakeSubsets[k].colors[i] != cs[i]) {
            eq = false;
            break;
          }
        }
        if (eq) return 32 + k;
      }
      return -1;
    }
    case kActTakeTwo:
      return 57 + a.param;
    case kActEvolve: {
      int p = -1, s = -1;
      if (find_face_up(st, a.card_idx, p, s) && (p == 1 || p == 2)) {
        return 68 + (p - 1) * 4 + s;
      }
      for (uint8_t j = 0; j < me.reserved_len; ++j) {
        if (me.reserved[j] == a.card_idx) return 76 + j;
      }
      return -1;
    }
    case kActEndTurn:
      return 79;
    case kActDiscard:
      return -1;
  }
  return -1;
}

inline void apply_rl_action_in_place(RLState& rs, int act_id) {
  if (act_id >= 62 && act_id < 68) {
    if (!rs.gs.awaiting_discard) throw std::runtime_error("Not awaiting discard");
    int t = act_id - 62;
    const PlayerState& me = rs.gs.players[rs.gs.current_player];
    if (me.tokens[t] - rs.pending_discard[t] <= 0) {
      throw std::runtime_error("DiscardOne token unavailable");
    }
    rs.pending_discard[t] += 1;
    rs.pending_discard_count += 1;
    int excess = me.tokens_total() - kHandLimit;
    if (rs.pending_discard_count == excess) {
      EngineAction da{};
      da.type = kActDiscard;
      for (int i = 0; i < 6; ++i) da.vals[i] = rs.pending_discard[i];
      apply_action_in_place(rs.gs, da);
      for (int i = 0; i < 6; ++i) rs.pending_discard[i] = 0;
      rs.pending_discard_count = 0;
    }
    return;
  }

  if (rs.pending_discard_count != 0) {
    throw std::runtime_error("Pending discard unfinished");
  }
  EngineAction eng = decode_rl_action_to_engine(rs, act_id);
  apply_action_in_place(rs.gs, eng);
}

inline RLState apply_rl_action(const RLState& prev, int act_id) {
  RLState next = prev;
  apply_rl_action_in_place(next, act_id);
  return next;
}

inline void apply_rl_pass_in_place(RLState& rs) {
  for (int i = 0; i < 6; ++i) rs.pending_discard[i] = 0;
  rs.pending_discard_count = 0;
  rs.gs = pass_turn(rs.gs);
}

inline RLState redact_rl_for_player(const RLState& rs, int viewer_idx, uint32_t determinize_seed) {
  RLState out = rs;
  out.gs = redact_for_player(rs.gs, viewer_idx, determinize_seed);
  return out;
}

}  // namespace pokezero
