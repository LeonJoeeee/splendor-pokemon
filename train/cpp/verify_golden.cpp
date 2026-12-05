// Slice A verification harness for C++17 engine, 80-slot RL action mapper,
// strict fair information-set feature encoder, and 1000-game conservation stress test.
// Reads decoded golden traces from stdin (fed by train/scripts/run_golden_verify.py).
#include <algorithm>
#include <cassert>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <iostream>
#include <sstream>
#include <string>
#include <unordered_map>
#include <vector>

#include "action_map.hpp"
#include "engine.hpp"
#include "features.hpp"

using namespace pokezero;

static std::unordered_map<std::string, int8_t> build_card_map() {
  std::unordered_map<std::string, int8_t> m;
  for (int i = 0; i < kNumCards; ++i) {
    m[kCards[i].id] = static_cast<int8_t>(i);
  }
  return m;
}

static int parse_color(const std::string& s) {
  for (int c = 0; c < 5; ++c) {
    if (s == kColorNames[c]) return c;
  }
  throw std::runtime_error("Unknown color: " + s);
}

static std::vector<std::string> split_str(const std::string& s, char delim) {
  std::vector<std::string> out;
  if (s.empty()) return out;
  std::stringstream ss(s);
  std::string item;
  while (std::getline(ss, item, delim)) out.push_back(item);
  return out;
}

static EngineAction parse_canonical_action(
    const std::string& spec,
    const std::unordered_map<std::string, int8_t>& id_map) {
  EngineAction a{};
  if (spec == "END_TURN") {
    a.type = kActEndTurn;
    return a;
  }
  auto parts = split_str(spec, ':');
  if (parts[0] == "TAKE_THREE") {
    a.type = kActTakeThree;
    auto cs = split_str(parts[1], ',');
    a.param = static_cast<int8_t>(cs.size());
    for (size_t i = 0; i < cs.size(); ++i) a.vals[i] = static_cast<int8_t>(parse_color(cs[i]));
    return a;
  }
  if (parts[0] == "TAKE_TWO") {
    a.type = kActTakeTwo;
    a.param = static_cast<int8_t>(parse_color(parts[1]));
    return a;
  }
  if (parts[0] == "RESERVE") {
    if (parts[1] == "B") {
      a.type = kActReserveBoard;
      a.card_idx = id_map.at(parts[2]);
    } else {
      a.type = kActReserveDeck;
      a.param = static_cast<int8_t>(std::stoi(parts[2]));
    }
    return a;
  }
  if (parts[0] == "BUY") {
    a.type = (parts[1] == "B") ? kActBuyBoard : kActBuyReserved;
    a.card_idx = id_map.at(parts[2]);
    if (parts.size() >= 4 && !parts[3].empty()) {
      auto ps = split_str(parts[3], ',');
      for (int i = 0; i < 6 && i < static_cast<int>(ps.size()); ++i) {
        a.vals[i] = static_cast<int8_t>(std::stoi(ps[i]));
      }
    }
    return a;
  }
  if (parts[0] == "DISCARD") {
    a.type = kActDiscard;
    auto ps = split_str(parts[1], ',');
    for (int i = 0; i < 6; ++i) a.vals[i] = static_cast<int8_t>(std::stoi(ps[i]));
    return a;
  }
  if (parts[0] == "EVOLVE") {
    a.type = kActEvolve;
    auto arrow = parts[1].find("->");
    a.from_card_idx = id_map.at(parts[1].substr(0, arrow));
    a.card_idx = id_map.at(parts[1].substr(arrow + 2));
    return a;
  }
  throw std::runtime_error("Cannot parse action: " + spec);
}

static void verify_rl_action_mapping_for_state(const GameState& st) {
  RLState rs = RLState::from_game(st);
  uint8_t mask[kNumActions];
  int rl_cnt = legal_rl_mask(rs, mask);
  auto eng_moves = legal_moves(st);

  if (st.awaiting_discard) {
    // Discard phase exposes individual token choices (62..67) covering canonical discard too.
    assert(rl_cnt >= 1);
    const EngineAction canon = canonical_discard(st.players[st.current_player]);
    RLState sim = rs;
    for (int t = 0; t < 6; ++t) {
      for (int k = 0; k < canon.vals[t]; ++k) {
        uint8_t m2[kNumActions];
        legal_rl_mask(sim, m2);
        assert(m2[62 + t] == 1);
        apply_rl_action_in_place(sim, 62 + t);
      }
    }
    assert(sim.pending_discard_count == 0);
    GameState direct = apply_action(st, canon);
    assert(state_fingerprint(sim.gs) == state_fingerprint(direct));
    return;
  }

  // Every engine move must map to an active bit in mask, and applying the RL action
  // must match applying the ORIGINAL engine move directly (for dual identical-species
  // evolutions, first matching owned copy matches exact fingerprint).
  uint8_t mapped_bits[kNumActions];
  EngineAction first_eng_for_rl[kNumActions];
  std::memset(mapped_bits, 0, sizeof(mapped_bits));
  for (const auto& m : eng_moves) {
    int rid = encode_engine_action_to_rl(st, m);
    assert(rid >= 0 && rid < kNumActions);
    assert(mask[rid] == 1);
    if (!mapped_bits[rid]) {
      mapped_bits[rid] = 1;
      first_eng_for_rl[rid] = m;
    }
  }
  for (int rid = 0; rid < kNumActions; ++rid) {
    assert(mask[rid] == mapped_bits[rid]);
    if (mask[rid]) {
      RLState next_rl = apply_rl_action(rs, rid);
      GameState next_eng = apply_action(st, first_eng_for_rl[rid]);
      assert(state_fingerprint(next_rl.gs) == state_fingerprint(next_eng));
    }
  }
}

static void test_arbitrary_non_canonical_discards() {
  GameState g = create_game(2, 42);
  // Give P0 12 tokens -> excess = 2; test a non-canonical custom discard (1 yellow + 1 master).
  PlayerState& p0 = g.players[0];
  p0.tokens[0] = 3;  // red (largest -> canonical would drop red/blue)
  p0.tokens[1] = 3;  // blue
  p0.tokens[2] = 2;  // black
  p0.tokens[3] = 2;  // pink
  p0.tokens[4] = 1;  // yellow
  p0.tokens[5] = 1;  // master
  g.awaiting_discard = true;

  RLState rs = RLState::from_game(g);
  assert(rs.remaining_discards() == 2);
  // Step 1: discard yellow (action 62 + 4 = 66)
  uint8_t mask[kNumActions];
  legal_rl_mask(rs, mask);
  assert(mask[66] == 1 && mask[67] == 1);
  apply_rl_action_in_place(rs, 66);
  assert(rs.gs.awaiting_discard == true);
  assert(rs.remaining_discards() == 1);
  // Yellow now 0 available, master still 1 available
  legal_rl_mask(rs, mask);
  assert(mask[66] == 0 && mask[67] == 1);
  // Step 2: discard master (action 67) -> completes discard atomically!
  apply_rl_action_in_place(rs, 67);
  assert(rs.gs.awaiting_discard == false);
  assert(rs.pending_discard_count == 0);
  assert(rs.gs.players[0].tokens_total() == 10);
  assert(rs.gs.players[0].tokens[4] == 0);
  assert(rs.gs.players[0].tokens[5] == 0);
  assert(rs.gs.players[0].tokens[0] == 3);
  std::cout << "[PASS] Arbitrary multi-step non-canonical discard test\n";
}

static void test_blind_reserve_and_hidden_invariance() {
  // Independent blind-reserve bookkeeping + direct slot-swap invariance test!
  GameState g = create_game(2, 777);
  // P0 executes a real ReserveDeck(stage=2) via reducer.
  EngineAction blind_act{};
  blind_act.type = kActReserveDeck;
  blind_act.param = 2;
  apply_action_in_place(g, blind_act);

  // 1. Verify blind_mask was explicitly set on P0 slot 0!
  assert(g.current_player == 1);
  assert(g.players[0].reserved_len == 1);
  assert(g.players[0].is_blind_reserved_slot(0));
  int8_t orig_blind_card = g.players[0].reserved[0];
  assert(kCards[orig_blind_card].pile == kPileTier2);

  // Also have P1 take tokens and P0 make a face-up reserve so P0 has [blind, open].
  EngineAction t3{};
  t3.type = kActTakeThree;
  t3.param = 3;
  t3.vals[0] = 0; t3.vals[1] = 1; t3.vals[2] = 2;
  apply_action_in_place(g, t3);
  EngineAction open_res{};
  open_res.type = kActReserveBoard;
  open_res.card_idx = g.decks[kPileTier1].face_up[0];
  apply_action_in_place(g, open_res);
  assert(g.current_player == 1);
  assert(g.players[0].reserved_len == 2);
  assert(g.players[0].is_blind_reserved_slot(0) == true);
  assert(g.players[0].is_blind_reserved_slot(1) == false);

  // 2. Construct mutated twin WITHOUT relying on blind_mask to locate slot 0:
  //    Directly swap P0.reserved[0] with the last card in tier2 draw_pile,
  //    reverse ALL 5 draw piles, and mutate rng_seed!
  GameState mutated = g;
  DeckState& d2 = mutated.decks[kPileTier2];
  assert(d2.remaining() >= 2);
  int8_t swap_card = d2.draw_pile[d2.draw_tail - 1];
  assert(swap_card != orig_blind_card);
  d2.draw_pile[d2.draw_tail - 1] = orig_blind_card;
  mutated.players[0].reserved[0] = swap_card;

  for (int p = 0; p < kNumPiles; ++p) {
    DeckState& d = mutated.decks[p];
    std::reverse(d.draw_pile + d.draw_head, d.draw_pile + d.draw_tail);
  }
  mutated.rng_seed = 0xDEADBEEFu;

  // 3. Verify P1's feature observation is 100% BYTE-IDENTICAL!
  float g1[kGlobalDim], c1[kNumCardSlots * kCardFeatDim];
  float g2[kGlobalDim], c2[kNumCardSlots * kCardFeatDim];
  encode_obs_2p(RLState::from_game(g), 1, g1, c1);
  encode_obs_2p(RLState::from_game(mutated), 1, g2, c2);
  assert(std::memcmp(g1, g2, sizeof(g1)) == 0);
  assert(std::memcmp(c1, c2, sizeof(c1)) == 0);

  // Also verify no NaN/Inf in observation features!
  for (int i = 0; i < kGlobalDim; ++i) assert(std::isfinite(g1[i]));
  for (int i = 0; i < kNumCardSlots * kCardFeatDim; ++i) assert(std::isfinite(c1[i]));

  // 4. Verify redact_for_player produces BIT-IDENTICAL determinized states for P1 (including unused tail bytes)!
  GameState r1 = redact_for_player(g, 1, 123456u);
  GameState r2 = redact_for_player(mutated, 1, 123456u);
  assert(state_fingerprint(r1) == state_fingerprint(r2));
  assert(r1.players[0].blind_mask == r2.players[0].blind_mask);
  for (int p = 0; p < kNumPiles; ++p) {
    assert(std::memcmp(r1.decks[p].draw_pile, r2.decks[p].draw_pile, kMaxDrawPile) == 0);
  }

  // Verify empty-slot RL decode throws cleanly instead of out-of-bounds read.
  GameState fresh = create_game(2, 1);
  bool caught_oob = false;
  try {
    (void)apply_rl_action(RLState::from_game(fresh), 14);
  } catch (const std::runtime_error&) {
    caught_oob = true;
  }
  assert(caught_oob);

  // Verify failed TakeThree does not mutate state.
  GameState partial = fresh;
  partial.token_pool[1] = 0;  // blue exhausted
  EngineAction bad_t3{};
  bad_t3.type = kActTakeThree;
  bad_t3.param = 2;
  bad_t3.vals[0] = 0;
  bad_t3.vals[1] = 1;
  bool caught_t3 = false;
  try {
    apply_action_in_place(partial, bad_t3);
  } catch (const std::runtime_error&) {
    caught_t3 = true;
  }
  assert(caught_t3);
  assert(partial.token_pool[0] == fresh.token_pool[0]);
  assert(partial.players[0].tokens[0] == 0);

  // 5. Verify P0's own observation DOES see P0's own blind reserve (c_self != c_mutated)!
  float sg1[kGlobalDim], sc1[kNumCardSlots * kCardFeatDim];
  float sg2[kGlobalDim], sc2[kNumCardSlots * kCardFeatDim];
  encode_obs_2p(RLState::from_game(g), 0, sg1, sc1);
  encode_obs_2p(RLState::from_game(mutated), 0, sg2, sc2);
  assert(std::memcmp(sc1, sc2, sizeof(sc1)) != 0);

  // 6. Verify removing blind slot 0 shifts blind_mask properly so remaining open slot 1 -> slot 0 is NOT blind!
  GameState g_buy = g;
  g_buy.current_player = 0;
  g_buy.players[0].tokens[5] = 10;  // master balls to buy slot 0
  EngineAction buy0{};
  buy0.type = kActBuyReserved;
  buy0.card_idx = orig_blind_card;
  apply_action_in_place(g_buy, buy0);
  assert(g_buy.players[0].reserved_len == 1);
  assert(g_buy.players[0].is_blind_reserved_slot(0) == false);

  // 7. Verify 3P & 4P blind-reserve fairness invariance + public owner_rel/stage retention!
  for (int np : {3, 4}) {
    GameState gm = create_game(np, static_cast<uint32_t>(7700 + np));
    EngineAction br{};
    br.type = kActReserveDeck;
    br.param = 2;  // tier2 blind reserve by P0
    apply_action_in_place(gm, br);
    assert(gm.players[0].reserved_len == 1 && gm.players[0].is_blind_reserved_slot(0));
    GameState gm_mut = gm;
    int8_t orig_c = gm_mut.players[0].reserved[0];
    DeckState& d2 = gm_mut.decks[1];
    int8_t swap_c = d2.draw_pile[d2.draw_tail - 1];
    d2.draw_pile[d2.draw_tail - 1] = orig_c;
    gm_mut.players[0].reserved[0] = swap_c;
    gm_mut.rng_seed ^= 0xCAFEBABEu;
    for (int v = 1; v < np; ++v) {
      float ag1[kGlobalDim], ac1[kNumCardSlots * kCardFeatDim];
      float ag2[kGlobalDim], ac2[kNumCardSlots * kCardFeatDim];
      encode_obs(RLState::from_game(gm), v, ag1, ac1);
      encode_obs(RLState::from_game(gm_mut), v, ag2, ac2);
      assert(std::memcmp(ag1, ag2, sizeof(ag1)) == 0);
      assert(std::memcmp(ac1, ac2, sizeof(ac1)) == 0);
      // Verify blind reserve slot encodes public stage (tier 2 -> f[10]=1) AND exact relative owner (r = (0 - v + np) % np)!
      int r_owner = (0 - v + np) % np;
      int slot = 14 + r_owner * 3;
      const float* sf = ac1 + slot * kCardFeatDim;
      assert(sf[0] == 1.0f);                // present
      assert(sf[1 + 7] == 1.0f);            // group_id == 7 (opp_blind_res)
      assert(sf[9 + 1] == 1.0f);            // stage 2 public tier
      assert(sf[12 + r_owner] == 1.0f);     // relative owner encoded
      for (int k = 16; k < kCardFeatDim; ++k) assert(sf[k] == 0.0f);  // all secret fields zeroed
    }
  }

  std::cout << "[PASS] Blind-reserve bookkeeping & 2P/3P/4P hidden-state fairness invariance test\n";
}

static void assert_strict_conservation(const GameState& gs) {
  const int color_sup = color_supply_for_players(gs.num_players);
  for (int t = 0; t < 6; ++t) {
    int sum = gs.token_pool[t];
    for (int i = 0; i < gs.num_players; ++i) {
      assert(gs.players[i].tokens[t] >= 0);
      sum += gs.players[i].tokens[t];
    }
    assert(sum == (t < 5 ? color_sup : kMasterSupply));
  }
  uint8_t card_seen[kNumCards];
  std::memset(card_seen, 0, sizeof(card_seen));
  auto mark = [&](int8_t cid) {
    assert(cid >= 0 && cid < kNumCards);
    assert(card_seen[cid] == 0);
    card_seen[cid] = 1;
  };
  for (int p = 0; p < kNumPiles; ++p) {
    for (int s = 0; s < kPileSlots[p]; ++s) {
      if (gs.decks[p].face_up[s] >= 0) mark(gs.decks[p].face_up[s]);
    }
    for (uint8_t i = gs.decks[p].draw_head; i < gs.decks[p].draw_tail; ++i) {
      mark(gs.decks[p].draw_pile[i]);
    }
  }
  for (int i = 0; i < gs.num_players; ++i) {
    const PlayerState& pl = gs.players[i];
    for (uint8_t k = 0; k < pl.purchased_len; ++k) mark(pl.purchased[k]);
    for (uint8_t k = 0; k < pl.reserved_len; ++k) mark(pl.reserved[k]);
    for (uint8_t k = 0; k < pl.evolved_len; ++k) mark(pl.evolved[k]);
  }
  for (int c = 0; c < kNumCards; ++c) assert(card_seen[c] == 1);
}

static void test_1000_game_stress() {
  int total_rl_steps = 0;
  for (int g_idx = 0; g_idx < 1000; ++g_idx) {
    int np = 2 + (g_idx % 3);
    GameState st = create_game(np, static_cast<uint32_t>(50000 + g_idx * 31));
    RLState rs = RLState::from_game(st);
    Mulberry32 rng(static_cast<uint32_t>(90000 + g_idx * 17));

    int guard = 0;
    while (!rs.gs.is_game_over && guard++ < 1500) {
      uint8_t mask[kNumActions];
      int cnt = legal_rl_mask(rs, mask);
      if (cnt == 0) {
        apply_rl_pass_in_place(rs);
      } else {
        int pick = rng.next_int(cnt);
        int chosen = -1;
        for (int a = 0; a < kNumActions; ++a) {
          if (mask[a]) {
            if (pick == 0) {
              chosen = a;
              break;
            }
            --pick;
          }
        }
        assert(chosen >= 0);
        apply_rl_action_in_place(rs, chosen);
        ++total_rl_steps;
      }
      assert_strict_conservation(rs.gs);
    }
    assert(rs.gs.is_game_over);
  }
  std::cout << "[PASS] 1000-game 2p/3p/4p RLState stress test (" << total_rl_steps
            << " RL steps, 100% per-color token & 90-unique-card conservation)\n";
}

int main() {
  const auto id_map = build_card_map();
  std::string line;

  int rng_checked = 0;
  int games_checked = 0;
  int steps_checked = 0;
  int dual_evo_steps_seen = 0;

  GameState cur{};
  bool in_game = false;

  while (std::getline(std::cin, line)) {
    if (line.empty()) continue;
    auto fields = split_str(line, '\t');
    const std::string& tag = fields[0];

    if (tag == "RNG") {
      uint32_t seed = static_cast<uint32_t>(std::stoul(fields[1]));
      auto expected = split_str(fields[2], ',');
      Mulberry32 rng(seed);
      for (size_t i = 0; i < expected.size(); ++i) {
        int got = rng.next_int(1000);
        int exp = std::stoi(expected[i]);
        if (got != exp) {
          std::cerr << "RNG mismatch seed=" << seed << " idx=" << i
                    << " got=" << got << " exp=" << exp << "\n";
          return 1;
        }
      }
      ++rng_checked;
    } else if (tag == "GAME") {
      uint32_t seed = static_cast<uint32_t>(std::stoul(fields[1]));
      int np = std::stoi(fields[2]);
      bool evo_res = (fields[3] == "1");
      const std::string& init_fp = fields[4];
      cur = create_game(np, seed, evo_res);
      std::string got_fp = state_fingerprint(cur);
      if (got_fp != init_fp) {
        std::cerr << "Initial FP mismatch seed=" << seed << "\nGOT: " << got_fp
                  << "\nEXP: " << init_fp << "\n";
        return 1;
      }
      in_game = true;
      ++games_checked;
    } else if (tag == "STEP") {
      assert(in_game);
      const std::string& exp_legal_joined = fields[1];
      const std::string& act_spec = fields[2];
      const std::string& exp_fp = fields[3];

      // 1. Engine-layer exact sorted legalMoves parity
      auto moves = legal_moves(cur);
      std::vector<std::string> got_legal;
      got_legal.reserve(moves.size());
      for (const auto& m : moves) got_legal.push_back(canonical_action_str(m));
      std::sort(got_legal.begin(), got_legal.end());

      // Track dual-same-species-evolution steps (e.g. seed 16839 step 73)
      if (cur.awaiting_evolve && moves.size() >= 3) ++dual_evo_steps_seen;

      std::string got_joined;
      for (size_t i = 0; i < got_legal.size(); ++i) {
        if (i > 0) got_joined += ";";
        got_joined += got_legal[i];
      }
      if (got_joined != exp_legal_joined) {
        std::cerr << "LegalMoves mismatch at step " << steps_checked
                  << "\nGOT: " << got_joined << "\nEXP: " << exp_legal_joined << "\n";
        return 1;
      }

      // 2. Action-map layer parity (separate from engine-layer golden list!)
      verify_rl_action_mapping_for_state(cur);

      // 3. Apply exact golden action and verify full state fingerprint
      if (act_spec == "PASS") {
        cur = pass_turn(cur);
      } else {
        EngineAction a = parse_canonical_action(act_spec, id_map);
        apply_action_in_place(cur, a);
      }
      std::string got_fp = state_fingerprint(cur);
      if (got_fp != exp_fp) {
        std::cerr << "State FP mismatch at step " << steps_checked
                  << " action=" << act_spec
                  << "\nGOT: " << got_fp << "\nEXP: " << exp_fp << "\n";
        return 1;
      }
      ++steps_checked;
    }
  }

  if (rng_checked != 3 || games_checked != 50 || steps_checked != 5479) {
    std::cerr << "Unexpected counts: rng=" << rng_checked
              << " games=" << games_checked << " steps=" << steps_checked << "\n";
    return 1;
  }
  std::cout << "[PASS] Engine golden parity: " << rng_checked << " RNG seeds, "
            << games_checked << " games, " << steps_checked
            << " steps (100% sorted legalMoves + full fingerprint + RL action map, "
            << dual_evo_steps_seen << " multi-evolution steps)\n";

  test_arbitrary_non_canonical_discards();
  test_blind_reserve_and_hidden_invariance();
  test_1000_game_stress();
  return 0;
}
