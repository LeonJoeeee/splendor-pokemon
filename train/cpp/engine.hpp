// Pure C++17 rules engine for Splendor: Pokémon (1:1 oracle parity with src/engine & app/lib/engine).
// Compact POD GameState (~900 bytes) enables fast memcpy cloning in multi-threaded MCTS.
#pragma once

#include <algorithm>
#include <array>
#include <cstdint>
#include <cstring>
#include <stdexcept>
#include <string>
#include <vector>

#include "cards_data.hpp"

namespace pokezero {

constexpr int kWinThreshold = 18;
constexpr int kHandLimit = 10;
constexpr int kMaxReserved = 3;
constexpr int kTakeTwoMinPile = 4;
constexpr int kMasterSupply = 5;
constexpr int kStalemateLimit = 100;
constexpr int kMaxPlayers = 4;
constexpr int kMaxDrawPile = 36;
constexpr int kMaxPurchased = 90;
constexpr int kMaxEvolved = 90;

inline int color_supply_for_players(int n) {
  switch (n) {
    case 2: return 4;
    case 3: return 5;
    case 4: return 7;
    default: throw std::invalid_argument("Player count must be 2..4");
  }
}

// Deterministic Mulberry32 matching src/engine/rng.ts & app/lib/engine/rng.dart bit-for-bit.
struct Mulberry32 {
  uint32_t a;
  explicit Mulberry32(uint32_t seed) : a(seed) {}

  double next() {
    a += 0x6D2B79F5u;
    uint32_t t = (a ^ (a >> 15)) * (1u | a);
    t = (t + ((t ^ (t >> 7)) * (61u | t))) ^ t;
    return static_cast<double>(t ^ (t >> 14)) / 4294967296.0;
  }

  int next_int(int max_exclusive) {
    return static_cast<int>(next() * static_cast<double>(max_exclusive));
  }

  template <typename T>
  void shuffle_in_place(T* data, int len) {
    for (int i = len - 1; i > 0; --i) {
      int j = next_int(i + 1);
      std::swap(data[i], data[j]);
    }
  }
};

enum ActionType : uint8_t {
  kActTakeThree = 0,
  kActTakeTwo = 1,
  kActReserveBoard = 2,
  kActReserveDeck = 3,
  kActBuyBoard = 4,
  kActBuyReserved = 5,
  kActDiscard = 6,
  kActEvolve = 7,
  kActEndTurn = 8,
};

struct EngineAction {
  ActionType type = kActEndTurn;
  int8_t card_idx = -1;       // Buy/ReserveBoard card index, or Evolve to_card_idx
  int8_t from_card_idx = -1;  // Evolve from_card_idx
  int8_t param = -1;          // TakeTwo color (0..4), ReserveDeck stage (1..3), TakeThree count (1..3)
  int8_t vals[6] = {0, 0, 0, 0, 0, 0};  // TakeThree colors[0..param-1], Discard tokens[6], or Buy payment[6]
};

struct DeckState {
  int8_t face_up[4] = {-1, -1, -1, -1};
  int8_t draw_pile[kMaxDrawPile] = {};
  uint8_t draw_head = 0;
  uint8_t draw_tail = 0;

  int remaining() const { return static_cast<int>(draw_tail) - static_cast<int>(draw_head); }
  bool empty_draw() const { return draw_head >= draw_tail; }

  int8_t pop_draw() {
    if (empty_draw()) return -1;
    return draw_pile[draw_head++];
  }
};

struct PlayerState {
  int8_t tokens[6] = {0, 0, 0, 0, 0, 0};
  int8_t bonuses[5] = {0, 0, 0, 0, 0};
  int8_t points = 0;
  int8_t purchased[kMaxPurchased] = {};
  uint8_t purchased_len = 0;
  int8_t reserved[kMaxReserved] = {-1, -1, -1};
  uint8_t reserved_len = 0;
  uint8_t blind_mask = 0;  // bit j == 1 iff reserved[j] was blind-reserved from deck
  int8_t evolved[kMaxEvolved] = {};
  uint8_t evolved_len = 0;

  int tokens_total() const {
    return tokens[0] + tokens[1] + tokens[2] + tokens[3] + tokens[4] + tokens[5];
  }

  int total_owned_count() const {
    return static_cast<int>(purchased_len) + static_cast<int>(evolved_len);
  }

  bool is_blind_reserved_slot(int slot) const {
    return (blind_mask & (1u << slot)) != 0;
  }

  bool meets_evo_cost(const int8_t evo_cost[5]) const {
    for (int c = 0; c < 5; ++c) {
      if (bonuses[c] < evo_cost[c]) return false;
    }
    return true;
  }

  void refresh_derived() {
    for (int c = 0; c < 5; ++c) bonuses[c] = 0;
    int pts = 0;
    for (uint8_t i = 0; i < purchased_len; ++i) {
      const CardDef& card = kCards[purchased[i]];
      bonuses[card.bonus_color] += card.bonus_amount;
      pts += card.points;
    }
    points = static_cast<int8_t>(pts);
  }

  int8_t remove_reserved_at(int slot) {
    int8_t card = reserved[slot];
    for (int j = slot; j + 1 < reserved_len; ++j) {
      reserved[j] = reserved[j + 1];
    }
    reserved[reserved_len - 1] = -1;
    --reserved_len;
    uint8_t low = static_cast<uint8_t>(blind_mask & ((1u << slot) - 1u));
    uint8_t high = static_cast<uint8_t>((blind_mask >> (slot + 1)) << slot);
    blind_mask = static_cast<uint8_t>(low | high);
    return card;
  }
};

struct GameState {
  PlayerState players[kMaxPlayers];
  DeckState decks[kNumPiles];
  int8_t token_pool[6] = {0, 0, 0, 0, 0, 0};
  uint8_t num_players = 2;
  uint8_t current_player = 0;
  uint8_t round_start_index = 0;
  uint16_t turn_number = 1;
  uint16_t last_progress_turn = 1;
  int8_t end_triggered_by = -1;
  int8_t winner_idx = -1;
  bool evolve_from_reserved = true;
  bool is_game_over = false;
  bool awaiting_discard = false;
  bool awaiting_evolve = false;
  uint32_t rng_seed = 0;

  int pool_total() const {
    return token_pool[0] + token_pool[1] + token_pool[2] +
           token_pool[3] + token_pool[4] + token_pool[5];
  }
};

inline bool compute_payment(const PlayerState& p, int card_idx, int8_t out_pay[6]) {
  const CardDef& card = kCards[card_idx];
  int shortfall = 0;
  for (int c = 0; c < 5; ++c) {
    int need = card.cost[c] - p.bonuses[c];
    if (need < 0) need = 0;
    int paid = need < p.tokens[c] ? need : p.tokens[c];
    shortfall += (need - paid);
    out_pay[c] = static_cast<int8_t>(paid);
  }
  int master_needed = shortfall + card.cost[5];
  if (p.tokens[5] < master_needed) return false;
  out_pay[5] = static_cast<int8_t>(master_needed);
  return true;
}

inline bool can_afford(const PlayerState& p, int card_idx) {
  int8_t pay[6];
  return compute_payment(p, card_idx, pay);
}

inline int effective_deficit(const PlayerState& p, int card_idx) {
  const CardDef& card = kCards[card_idx];
  int free_master = p.tokens[5] - card.cost[5];
  int miss = 0;
  if (free_master < 0) {
    miss = -free_master;
    free_master = 0;
  }
  for (int c = 0; c < 5; ++c) {
    int need = card.cost[c] - p.bonuses[c];
    if (need <= 0) continue;
    int shortfall = need - p.tokens[c];
    if (shortfall > 0) {
      int cover = shortfall < free_master ? shortfall : free_master;
      free_master -= cover;
      miss += (shortfall - cover);
    }
  }
  return miss;
}

inline GameState create_game(int num_players, uint32_t seed, bool evolve_from_reserved = true) {
  if (num_players < 2 || num_players > 4) {
    throw std::invalid_argument("num_players must be 2..4");
  }
  GameState st{};
  st.num_players = static_cast<uint8_t>(num_players);
  st.current_player = 0;
  st.round_start_index = 0;
  st.turn_number = 1;
  st.last_progress_turn = 1;
  st.end_triggered_by = -1;
  st.winner_idx = -1;
  st.evolve_from_reserved = evolve_from_reserved;
  st.is_game_over = false;
  st.awaiting_discard = false;
  st.awaiting_evolve = false;
  st.rng_seed = seed;

  int sup = color_supply_for_players(num_players);
  for (int c = 0; c < 5; ++c) st.token_pool[c] = static_cast<int8_t>(sup);
  st.token_pool[5] = kMasterSupply;

  int8_t by_pile[kNumPiles][kMaxDrawPile];
  int by_pile_len[kNumPiles] = {0, 0, 0, 0, 0};
  for (int i = 0; i < kNumCards; ++i) {
    int p = kCards[i].pile;
    by_pile[p][by_pile_len[p]++] = static_cast<int8_t>(i);
  }

  Mulberry32 rng(seed);
  for (int p = 0; p < kNumPiles; ++p) {
    rng.shuffle_in_place(by_pile[p], by_pile_len[p]);
    DeckState& d = st.decks[p];
    int slots = kPileSlots[p];
    int pos = 0;
    for (int s = 0; s < 4; ++s) d.face_up[s] = -1;
    for (int s = 0; s < slots && pos < by_pile_len[p]; ++s) {
      d.face_up[s] = by_pile[p][pos++];
    }
    d.draw_head = 0;
    d.draw_tail = 0;
    while (pos < by_pile_len[p]) {
      d.draw_pile[d.draw_tail++] = by_pile[p][pos++];
    }
  }
  return st;
}

inline int game_winners(const GameState& st, int out_winners[kMaxPlayers]) {
  int max_p = -1;
  for (int i = 0; i < st.num_players; ++i) {
    if (st.players[i].points > max_p) max_p = st.players[i].points;
  }
  int cand[kMaxPlayers];
  int n = 0;
  for (int i = 0; i < st.num_players; ++i) {
    if (st.players[i].points == max_p) cand[n++] = i;
  }
  int max_evo = -1;
  for (int i = 0; i < n; ++i) {
    int e = st.players[cand[i]].evolved_len;
    if (e > max_evo) max_evo = e;
  }
  int n2 = 0;
  for (int i = 0; i < n; ++i) {
    if (st.players[cand[i]].evolved_len == max_evo) cand[n2++] = cand[i];
  }
  int max_own = -1;
  for (int i = 0; i < n2; ++i) {
    int o = st.players[cand[i]].total_owned_count();
    if (o > max_own) max_own = o;
  }
  int n3 = 0;
  for (int i = 0; i < n2; ++i) {
    if (st.players[cand[i]].total_owned_count() == max_own) {
      out_winners[n3++] = cand[i];
    }
  }
  return n3;
}

inline bool has_legal_evolution(const GameState& st, const PlayerState& me) {
  for (uint8_t i = 0; i < me.purchased_len; ++i) {
    const CardDef& x = kCards[me.purchased[i]];
    if (!x.can_evolve) continue;
    if (!me.meets_evo_cost(x.evo_cost)) continue;
    int target_sp = x.evolves_to_species;
    for (int p = 0; p < 3; ++p) {
      for (int s = 0; s < kPileSlots[p]; ++s) {
        int8_t cid = st.decks[p].face_up[s];
        if (cid >= 0 && kCards[cid].kind == kKindNormal &&
            kCards[cid].species_idx == target_sp) {
          return true;
        }
      }
    }
    if (st.evolve_from_reserved) {
      for (uint8_t j = 0; j < me.reserved_len; ++j) {
        int8_t cid = me.reserved[j];
        if (kCards[cid].kind == kKindNormal &&
            kCards[cid].species_idx == target_sp) {
          return true;
        }
      }
    }
  }
  return false;
}

inline void legal_evolutions(const GameState& st, const PlayerState& me,
                             std::vector<EngineAction>& out) {
  for (uint8_t i = 0; i < me.purchased_len; ++i) {
    int8_t from_id = me.purchased[i];
    const CardDef& x = kCards[from_id];
    if (!x.can_evolve) continue;
    if (!me.meets_evo_cost(x.evo_cost)) continue;
    int target_sp = x.evolves_to_species;

    for (int p = 0; p < kNumPiles; ++p) {
      for (int s = 0; s < kPileSlots[p]; ++s) {
        int8_t cid = st.decks[p].face_up[s];
        if (cid >= 0 && kCards[cid].kind == kKindNormal &&
            kCards[cid].species_idx == target_sp) {
          EngineAction a{};
          a.type = kActEvolve;
          a.from_card_idx = from_id;
          a.card_idx = cid;
          out.push_back(a);
        }
      }
    }
    if (st.evolve_from_reserved) {
      for (uint8_t j = 0; j < me.reserved_len; ++j) {
        int8_t cid = me.reserved[j];
        if (kCards[cid].kind == kKindNormal &&
            kCards[cid].species_idx == target_sp) {
          EngineAction a{};
          a.type = kActEvolve;
          a.from_card_idx = from_id;
          a.card_idx = cid;
          out.push_back(a);
        }
      }
    }
  }
}

inline EngineAction canonical_discard(const PlayerState& me) {
  EngineAction a{};
  a.type = kActDiscard;
  int excess = me.tokens_total() - kHandLimit;
  while (excess > 0) {
    int pick = 5;
    int pick_n = -1;
    for (int c = 0; c < 5; ++c) {
      int avail = me.tokens[c] - a.vals[c];
      if (avail > pick_n) {
        pick_n = avail;
        pick = c;
      }
    }
    if (pick_n <= 0) pick = 5;
    a.vals[pick] += 1;
    --excess;
  }
  return a;
}

inline std::vector<EngineAction> legal_moves(const GameState& st) {
  std::vector<EngineAction> moves;
  if (st.is_game_over) return moves;
  const PlayerState& me = st.players[st.current_player];

  if (st.awaiting_discard) {
    moves.push_back(canonical_discard(me));
    return moves;
  }
  if (st.awaiting_evolve) {
    legal_evolutions(st, me, moves);
    EngineAction end{};
    end.type = kActEndTurn;
    moves.push_back(end);
    return moves;
  }

  moves.reserve(64);
  // (D) Buy board + reserved
  for (int p = 0; p < kNumPiles; ++p) {
    for (int s = 0; s < kPileSlots[p]; ++s) {
      int8_t cid = st.decks[p].face_up[s];
      if (cid < 0) continue;
      EngineAction a{};
      a.type = kActBuyBoard;
      a.card_idx = cid;
      if (compute_payment(me, cid, a.vals)) moves.push_back(a);
    }
  }
  for (uint8_t j = 0; j < me.reserved_len; ++j) {
    int8_t cid = me.reserved[j];
    EngineAction a{};
    a.type = kActBuyReserved;
    a.card_idx = cid;
    if (compute_payment(me, cid, a.vals)) moves.push_back(a);
  }

  // (B) Take 2 same color
  for (int c = 0; c < 5; ++c) {
    if (st.token_pool[c] >= kTakeTwoMinPile) {
      EngineAction a{};
      a.type = kActTakeTwo;
      a.param = static_cast<int8_t>(c);
      moves.push_back(a);
    }
  }

  // (A) Take 1..3 distinct colors
  int avail[5];
  int na = 0;
  for (int c = 0; c < 5; ++c) {
    if (st.token_pool[c] > 0) avail[na++] = c;
  }
  for (int i = 0; i < na; ++i) {
    EngineAction a1{};
    a1.type = kActTakeThree;
    a1.param = 1;
    a1.vals[0] = static_cast<int8_t>(avail[i]);
    moves.push_back(a1);
    for (int j = i + 1; j < na; ++j) {
      EngineAction a2{};
      a2.type = kActTakeThree;
      a2.param = 2;
      a2.vals[0] = static_cast<int8_t>(avail[i]);
      a2.vals[1] = static_cast<int8_t>(avail[j]);
      moves.push_back(a2);
      for (int k = j + 1; k < na; ++k) {
        EngineAction a3{};
        a3.type = kActTakeThree;
        a3.param = 3;
        a3.vals[0] = static_cast<int8_t>(avail[i]);
        a3.vals[1] = static_cast<int8_t>(avail[j]);
        a3.vals[2] = static_cast<int8_t>(avail[k]);
        moves.push_back(a3);
      }
    }
  }

  // (C) Reserve: normal tiers only
  if (me.reserved_len < kMaxReserved) {
    for (int p = 0; p < 3; ++p) {
      const DeckState& d = st.decks[p];
      for (int s = 0; s < kPileSlots[p]; ++s) {
        if (d.face_up[s] >= 0) {
          EngineAction a{};
          a.type = kActReserveBoard;
          a.card_idx = d.face_up[s];
          moves.push_back(a);
        }
      }
      if (!d.empty_draw()) {
        EngineAction a{};
        a.type = kActReserveDeck;
        a.param = static_cast<int8_t>(p + 1);
        moves.push_back(a);
      }
    }
  }
  return moves;
}

inline void finish_game_in_place(GameState& st) {
  int winners[kMaxPlayers] = {0, 0, 0, 0};
  int nw = game_winners(st, winners);
  st.is_game_over = true;
  st.winner_idx = (nw > 0) ? static_cast<int8_t>(winners[0]) : 0;
}

inline void advance_turn_in_place(GameState& st) {
  st.awaiting_evolve = false;
  if (st.end_triggered_by < 0) {
    for (int i = 0; i < st.num_players; ++i) {
      if (st.players[i].points >= kWinThreshold) {
        st.end_triggered_by = static_cast<int8_t>(i);
        break;
      }
    }
  }
  uint8_t next_idx = static_cast<uint8_t>((st.current_player + 1) % st.num_players);
  st.turn_number += 1;

  bool any_reached = false;
  for (int i = 0; i < st.num_players; ++i) {
    if (st.players[i].points >= kWinThreshold) {
      any_reached = true;
      break;
    }
  }
  if (next_idx == st.round_start_index && any_reached) {
    finish_game_in_place(st);
    return;
  }
  if (static_cast<int>(st.turn_number) - static_cast<int>(st.last_progress_turn) > kStalemateLimit) {
    finish_game_in_place(st);
    return;
  }
  st.current_player = next_idx;
}

inline void enter_evolve_or_advance(GameState& st) {
  if (has_legal_evolution(st, st.players[st.current_player])) {
    st.awaiting_evolve = true;
  } else {
    advance_turn_in_place(st);
  }
}

inline bool find_face_up(const GameState& st, int8_t card_idx, int& out_pile, int& out_slot) {
  for (int p = 0; p < kNumPiles; ++p) {
    for (int s = 0; s < kPileSlots[p]; ++s) {
      if (st.decks[p].face_up[s] == card_idx) {
        out_pile = p;
        out_slot = s;
        return true;
      }
    }
  }
  return false;
}

inline void refill_slot(GameState& st, int pile, int slot) {
  st.decks[pile].face_up[slot] = st.decks[pile].pop_draw();
}

// Applies any valid EngineAction (including arbitrary valid human discards) in place.
// Throws std::runtime_error on rule violation.
inline void apply_action_in_place(GameState& st, const EngineAction& act) {
  if (st.is_game_over) throw std::runtime_error("Game already over");
  if (st.awaiting_discard && act.type != kActDiscard) {
    throw std::runtime_error("Must discard to 10 first");
  }
  if (st.awaiting_evolve && act.type != kActEvolve && act.type != kActEndTurn) {
    throw std::runtime_error("Must evolve or end turn");
  }
  if ((act.type == kActEvolve || act.type == kActEndTurn) && !st.awaiting_evolve) {
    throw std::runtime_error("Not in evolve phase");
  }

  PlayerState& me = st.players[st.current_player];

  switch (act.type) {
    case kActTakeThree: {
      if (act.param < 1 || act.param > 3) throw std::runtime_error("TakeThree count must be 1..3");
      bool seen[5] = {false, false, false, false, false};
      for (int i = 0; i < act.param; ++i) {
        int c = act.vals[i];
        if (c < 0 || c >= 5 || seen[c]) throw std::runtime_error("TakeThree colors must be distinct 0..4");
        seen[c] = true;
        if (st.token_pool[c] <= 0) throw std::runtime_error("TakeThree empty color");
      }
      for (int i = 0; i < act.param; ++i) {
        int c = act.vals[i];
        st.token_pool[c] -= 1;
        me.tokens[c] += 1;
      }
      break;
    }
    case kActTakeTwo: {
      int c = act.param;
      if (c < 0 || c >= 5 || st.token_pool[c] < kTakeTwoMinPile) {
        throw std::runtime_error("TakeTwo invalid");
      }
      st.token_pool[c] -= 2;
      me.tokens[c] += 2;
      break;
    }
    case kActReserveBoard: {
      if (me.reserved_len >= kMaxReserved) throw std::runtime_error("Reserved full");
      int p = -1, s = -1;
      if (!find_face_up(st, act.card_idx, p, s)) throw std::runtime_error("ReserveBoard not found");
      if (kCards[act.card_idx].kind != kKindNormal) throw std::runtime_error("Cannot reserve rare/legendary");
      refill_slot(st, p, s);
      me.reserved[me.reserved_len] = act.card_idx;
      // Non-blind: ensure bit is 0
      me.blind_mask &= static_cast<uint8_t>(~(1u << me.reserved_len));
      ++me.reserved_len;
      if (st.token_pool[5] > 0) {
        st.token_pool[5] -= 1;
        me.tokens[5] += 1;
      }
      break;
    }
    case kActReserveDeck: {
      if (me.reserved_len >= kMaxReserved) throw std::runtime_error("Reserved full");
      int stage = act.param;
      if (stage < 1 || stage > 3) throw std::runtime_error("ReserveDeck stage 1..3");
      DeckState& d = st.decks[stage - 1];
      if (d.empty_draw()) throw std::runtime_error("ReserveDeck empty");
      int8_t cid = d.pop_draw();
      me.reserved[me.reserved_len] = cid;
      me.blind_mask |= static_cast<uint8_t>(1u << me.reserved_len);
      ++me.reserved_len;
      if (st.token_pool[5] > 0) {
        st.token_pool[5] -= 1;
        me.tokens[5] += 1;
      }
      break;
    }
    case kActBuyBoard: {
      int p = -1, s = -1;
      if (!find_face_up(st, act.card_idx, p, s)) throw std::runtime_error("BuyBoard not found");
      int8_t pay[6];
      if (!compute_payment(me, act.card_idx, pay)) throw std::runtime_error("Cannot afford board card");
      for (int t = 0; t < 6; ++t) {
        me.tokens[t] -= pay[t];
        st.token_pool[t] += pay[t];
      }
      refill_slot(st, p, s);
      me.purchased[me.purchased_len++] = act.card_idx;
      me.refresh_derived();
      st.last_progress_turn = st.turn_number;
      break;
    }
    case kActBuyReserved: {
      int slot = -1;
      for (uint8_t j = 0; j < me.reserved_len; ++j) {
        if (me.reserved[j] == act.card_idx) {
          slot = j;
          break;
        }
      }
      if (slot < 0) throw std::runtime_error("BuyReserved not found");
      int8_t pay[6];
      if (!compute_payment(me, act.card_idx, pay)) throw std::runtime_error("Cannot afford reserved card");
      for (int t = 0; t < 6; ++t) {
        me.tokens[t] -= pay[t];
        st.token_pool[t] += pay[t];
      }
      me.remove_reserved_at(slot);
      me.purchased[me.purchased_len++] = act.card_idx;
      me.refresh_derived();
      st.last_progress_turn = st.turn_number;
      break;
    }
    case kActDiscard: {
      if (!st.awaiting_discard) throw std::runtime_error("Not awaiting discard");
      int excess = me.tokens_total() - kHandLimit;
      int sum = 0;
      for (int t = 0; t < 6; ++t) {
        if (act.vals[t] < 0 || act.vals[t] > me.tokens[t]) {
          throw std::runtime_error("Invalid discard amount");
        }
        sum += act.vals[t];
      }
      if (sum != excess) throw std::runtime_error("Discard sum != excess");
      for (int t = 0; t < 6; ++t) {
        me.tokens[t] -= act.vals[t];
        st.token_pool[t] += act.vals[t];
      }
      st.awaiting_discard = false;
      enter_evolve_or_advance(st);
      return;
    }
    case kActEvolve: {
      int from_pos = -1;
      for (uint8_t i = 0; i < me.purchased_len; ++i) {
        if (me.purchased[i] == act.from_card_idx) {
          from_pos = i;
          break;
        }
      }
      if (from_pos < 0) throw std::runtime_error("Evolve source not owned");
      const CardDef& src = kCards[act.from_card_idx];
      if (!src.can_evolve || !me.meets_evo_cost(src.evo_cost)) {
        throw std::runtime_error("Evolve requirements unmet");
      }
      int bp = -1, bs = -1;
      int res_slot = -1;
      bool from_board = find_face_up(st, act.card_idx, bp, bs);
      if (!from_board && st.evolve_from_reserved) {
        for (uint8_t j = 0; j < me.reserved_len; ++j) {
          if (me.reserved[j] == act.card_idx) {
            res_slot = j;
            break;
          }
        }
      }
      if (!from_board && res_slot < 0) throw std::runtime_error("Evolve target unavailable");
      const CardDef& dst = kCards[act.card_idx];
      if (dst.kind != kKindNormal || dst.species_idx != src.evolves_to_species) {
        throw std::runtime_error("Evolve target species mismatch");
      }
      // Preserve order of remaining purchased cards (matches TS/Dart splice + push)
      for (uint8_t i = static_cast<uint8_t>(from_pos); i + 1 < me.purchased_len; ++i) {
        me.purchased[i] = me.purchased[i + 1];
      }
      --me.purchased_len;
      me.evolved[me.evolved_len++] = act.from_card_idx;
      if (from_board) {
        refill_slot(st, bp, bs);
      } else {
        me.remove_reserved_at(res_slot);
      }
      me.purchased[me.purchased_len++] = act.card_idx;
      me.refresh_derived();
      st.last_progress_turn = st.turn_number;
      advance_turn_in_place(st);
      return;
    }
    case kActEndTurn: {
      advance_turn_in_place(st);
      return;
    }
  }

  if (me.tokens_total() > kHandLimit) {
    st.awaiting_discard = true;
    return;
  }
  enter_evolve_or_advance(st);
}

inline GameState apply_action(const GameState& prev, const EngineAction& act) {
  GameState next = prev;
  apply_action_in_place(next, act);
  return next;
}

inline GameState pass_turn(const GameState& prev) {
  if (prev.is_game_over) return prev;
  GameState next = prev;
  advance_turn_in_place(next);
  return next;
}

// Fair information-set redaction + determinization matching app/lib/engine/apply.dart 1:1.
inline GameState redact_for_player(const GameState& st, int viewer_idx, uint32_t determinize_seed) {
  GameState out = st;
  int8_t hidden[kNumPiles][kMaxDrawPile];
  int hlen[kNumPiles] = {0, 0, 0, 0, 0};

  for (int p = 0; p < kNumPiles; ++p) {
    const DeckState& d = st.decks[p];
    for (uint8_t i = d.draw_head; i < d.draw_tail; ++i) {
      hidden[p][hlen[p]++] = d.draw_pile[i];
    }
  }

  int opp_slots[kMaxPlayers][kMaxReserved];
  int opp_slot_cnt[kMaxPlayers] = {0, 0, 0, 0};
  for (int i = 0; i < st.num_players; ++i) {
    if (i == viewer_idx) continue;
    const PlayerState& pl = st.players[i];
    for (uint8_t j = 0; j < pl.reserved_len; ++j) {
      if (pl.is_blind_reserved_slot(j)) {
        int8_t cid = pl.reserved[j];
        int p = kCards[cid].pile;
        hidden[p][hlen[p]++] = cid;
        opp_slots[i][opp_slot_cnt[i]++] = j;
      }
    }
  }

  Mulberry32 rng(determinize_seed);
  for (int p = 0; p < kNumPiles; ++p) {
    std::sort(hidden[p], hidden[p] + hlen[p]);
    rng.shuffle_in_place(hidden[p], hlen[p]);
  }

  for (int i = 0; i < st.num_players; ++i) {
    if (opp_slot_cnt[i] == 0) continue;
    PlayerState& pl = out.players[i];
    for (int k = 0; k < opp_slot_cnt[i]; ++k) {
      int slot = opp_slots[i][k];
      int orig_pile = kCards[st.players[i].reserved[slot]].pile;
      int8_t sampled = hidden[orig_pile][--hlen[orig_pile]];
      pl.reserved[slot] = sampled;
      pl.blind_mask |= static_cast<uint8_t>(1u << slot);
    }
  }

  for (int p = 0; p < kNumPiles; ++p) {
    DeckState& d = out.decks[p];
    d.draw_head = 0;
    d.draw_tail = static_cast<uint8_t>(hlen[p]);
    for (int i = 0; i < hlen[p]; ++i) {
      d.draw_pile[i] = hidden[p][i];
    }
    for (int i = hlen[p]; i < kMaxDrawPile; ++i) {
      d.draw_pile[i] = -1;
    }
  }
  out.rng_seed = 0;
  return out;
}

inline int total_tokens_in_play(const GameState& st) {
  int sum = st.pool_total();
  for (int i = 0; i < st.num_players; ++i) sum += st.players[i].tokens_total();
  return sum;
}

inline int total_cards_in_play(const GameState& st) {
  int sum = 0;
  for (int p = 0; p < kNumPiles; ++p) {
    sum += st.decks[p].remaining();
    for (int s = 0; s < kPileSlots[p]; ++s) {
      if (st.decks[p].face_up[s] >= 0) ++sum;
    }
  }
  for (int i = 0; i < st.num_players; ++i) {
    sum += st.players[i].purchased_len + st.players[i].reserved_len + st.players[i].evolved_len;
  }
  return sum;
}

inline std::string canonical_action_str(const EngineAction& a) {
  switch (a.type) {
    case kActTakeThree: {
      std::string s = "TAKE_THREE:";
      for (int i = 0; i < a.param; ++i) {
        if (i > 0) s += ",";
        s += kColorNames[a.vals[i]];
      }
      return s;
    }
    case kActTakeTwo:
      return std::string("TAKE_TWO:") + kColorNames[a.param];
    case kActReserveBoard:
      return std::string("RESERVE:B:") + kCards[a.card_idx].id;
    case kActReserveDeck:
      return "RESERVE:D:" + std::to_string(a.param);
    case kActBuyBoard:
    case kActBuyReserved: {
      std::string s = (a.type == kActBuyBoard ? "BUY:B:" : "BUY:R:");
      s += kCards[a.card_idx].id;
      s += ":";
      for (int t = 0; t < 6; ++t) {
        if (t > 0) s += ",";
        s += std::to_string(a.vals[t]);
      }
      return s;
    }
    case kActDiscard: {
      std::string s = "DISCARD:";
      for (int t = 0; t < 6; ++t) {
        if (t > 0) s += ",";
        s += std::to_string(a.vals[t]);
      }
      return s;
    }
    case kActEvolve:
      return std::string("EVOLVE:") + kCards[a.from_card_idx].id + "->" + kCards[a.card_idx].id;
    case kActEndTurn:
      return "END_TURN";
  }
  return "";
}

inline std::string state_fingerprint(const GameState& s) {
  std::string out;
  out.reserve(1024);
  out += "t=" + std::to_string(s.turn_number);
  out += "#cur=" + std::to_string(s.current_player);
  out += "#lp=" + std::to_string(s.last_progress_turn);
  out += "#end=" + (s.end_triggered_by < 0 ? std::string("n") : std::to_string(s.end_triggered_by));
  out += "#over=" + std::string(s.is_game_over ? "1" : "0");
  out += "#win=" + (s.winner_idx < 0 ? std::string("n") : ("P" + std::to_string(s.winner_idx)));
  out += "#ws=";
  if (s.is_game_over) {
    int ws[kMaxPlayers];
    int nw = game_winners(s, ws);
    for (int i = 0; i < nw; ++i) {
      if (i > 0) out += ",";
      out += "P" + std::to_string(ws[i]);
    }
  }
  out += "#disc=" + std::string(s.awaiting_discard ? "1" : "0");
  out += "#evo=" + std::string(s.awaiting_evolve ? "1" : "0");
  out += "#pool=";
  for (int t = 0; t < 6; ++t) {
    if (t > 0) out += ",";
    out += std::to_string(s.token_pool[t]);
  }
  out += "#decks=";
  for (int p = 0; p < kNumPiles; ++p) {
    if (p > 0) out += ";";
    out += kPileWireNames[p];
    out += "[";
    for (int sl = 0; sl < kPileSlots[p]; ++sl) {
      if (sl > 0) out += ",";
      int8_t c = s.decks[p].face_up[sl];
      out += (c < 0 ? "_" : kCards[c].id);
    }
    out += "|";
    for (uint8_t i = s.decks[p].draw_head; i < s.decks[p].draw_tail; ++i) {
      if (i > s.decks[p].draw_head) out += ",";
      out += kCards[s.decks[p].draw_pile[i]].id;
    }
    out += "]";
  }
  out += "#players=";
  for (int i = 0; i < s.num_players; ++i) {
    if (i > 0) out += "|";
    const PlayerState& pl = s.players[i];
    out += "P" + std::to_string(i) + ":" + std::to_string(pl.points) + ":tk(";
    for (int t = 0; t < 6; ++t) {
      if (t > 0) out += ",";
      out += std::to_string(pl.tokens[t]);
    }
    out += "):bn(";
    for (int c = 0; c < 5; ++c) {
      if (c > 0) out += ",";
      out += std::to_string(pl.bonuses[c]);
    }
    out += "):pur(";
    for (uint8_t k = 0; k < pl.purchased_len; ++k) {
      if (k > 0) out += ",";
      out += kCards[pl.purchased[k]].id;
    }
    out += "):res(";
    for (uint8_t k = 0; k < pl.reserved_len; ++k) {
      if (k > 0) out += ",";
      out += kCards[pl.reserved[k]].id;
    }
    out += "):evo(";
    for (uint8_t k = 0; k < pl.evolved_len; ++k) {
      if (k > 0) out += ",";
      out += kCards[pl.evolved[k]].id;
    }
    out += ")";
  }
  return out;
}

}  // namespace pokezero
