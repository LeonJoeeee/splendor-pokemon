"""PokeZeroNet (PZ02): Unified 2P/3P/4P Slot-Group-Equivariant MaxN Set-Transformer.

Architecture highlights:
- Token 0: global public state projection (176 -> d_model)
- Tokens 1..26: 26 card entity slots (58 -> d_model) with ZERO slot-index positional
  encoding (slot group + public tier + relative seat owner are encoded inside card_feat),
  giving exact 4!^3 * 3!^4 = 17,915,904x permutation equivariance by construction!
- Empty card slots (present == 0) are masked out in both self-attention and pooling.
- Structured 80-action policy head (identical across 2P, 3P, and 4P).
- MaxN Multi-Player Value Head: 4-seat relative win-share logits masked by active seats
  read directly from obs_global[:, SEAT_ACTIVE_INDICES], producing valid probabilities
  summing to 1.0 over active seats (0.0 for inactive seats in 2P/3P).
- KataGo Auxiliary Heads: 4-seat relative final score_diff + remaining turns.
- Export format: PZ02-fp16 (~1.7 MB binary, zero runtime framework dependency).
"""

from __future__ import annotations

import json
import struct
from dataclasses import asdict, dataclass
from pathlib import Path

import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F

from .cpp_bridge import (
    CARD_FEAT_DIM,
    GLOBAL_DIM,
    MAX_SEATS,
    NUM_ACTIONS,
    NUM_CARD_SLOTS,
    SEAT_ACTIVE_INDICES,
)


@dataclass
class ModelConfig:
    global_dim: int = GLOBAL_DIM
    card_feat_dim: int = CARD_FEAT_DIM
    num_card_slots: int = NUM_CARD_SLOTS
    num_actions: int = NUM_ACTIONS
    max_seats: int = MAX_SEATS
    d_model: int = 144
    n_heads: int = 4
    n_layers: int = 4
    d_ff: int = 288
    dropout: float = 0.10


class PreLNTransformerBlock(nn.Module):
    def __init__(self, d_model: int, n_heads: int, d_ff: int, dropout: float = 0.0) -> None:
        super().__init__()
        assert d_model % n_heads == 0
        self.d_model = d_model
        self.n_heads = n_heads
        self.head_dim = d_model // n_heads

        self.ln1 = nn.LayerNorm(d_model)
        self.qkv = nn.Linear(d_model, 3 * d_model)
        self.out_proj = nn.Linear(d_model, d_model)

        self.ln2 = nn.LayerNorm(d_model)
        self.ff1 = nn.Linear(d_model, d_ff)
        self.ff_drop = nn.Dropout(dropout)
        self.ff2 = nn.Linear(d_ff, d_model)

    def forward(self, x: torch.Tensor, key_valid_mask: torch.Tensor) -> torch.Tensor:
        # x: [B, 27, D], key_valid_mask: [B, 27] bool (True = valid token)
        b, s, d = x.shape
        h = self.ln1(x)
        qkv = self.qkv(h).view(b, s, 3, self.n_heads, self.head_dim)
        q, k, v = qkv.unbind(dim=2)
        q = q.transpose(1, 2)
        k = k.transpose(1, 2)
        v = v.transpose(1, 2)

        attn_mask = (~key_valid_mask)[:, None, None, :].to(q.dtype) * (-1e4)
        attn_out = F.scaled_dot_product_attention(q, k, v, attn_mask=attn_mask)
        attn_out = attn_out.transpose(1, 2).contiguous().view(b, s, d)
        x = x + self.out_proj(attn_out)

        h2 = self.ln2(x)
        x = x + self.ff2(self.ff_drop(F.gelu(self.ff1(h2))))
        return x


class PokeZeroNet(nn.Module):
    def __init__(self, cfg: ModelConfig | None = None) -> None:
        super().__init__()
        self.cfg = cfg or ModelConfig()
        d = self.cfg.d_model

        self.global_proj = nn.Sequential(
            nn.Linear(self.cfg.global_dim, d),
            nn.LayerNorm(d),
            nn.GELU(),
        )
        self.card_proj = nn.Sequential(
            nn.Linear(self.cfg.card_feat_dim, d),
            nn.LayerNorm(d),
            nn.GELU(),
        )

        self.blocks = nn.ModuleList(
            [
                PreLNTransformerBlock(d, self.cfg.n_heads, self.cfg.d_ff, self.cfg.dropout)
                for _ in range(self.cfg.n_layers)
            ]
        )
        self.final_ln = nn.LayerNorm(d)

        # Shared slot-equivariant policy heads (identical 80-action layout for 2P/3P/4P)
        self.buy_head = nn.Sequential(
            nn.Linear(2 * d, d // 2),
            nn.GELU(),
            nn.Linear(d // 2, 1),
        )
        self.reserve_head = nn.Sequential(
            nn.Linear(2 * d, d // 2),
            nn.GELU(),
            nn.Linear(d // 2, 1),
        )
        self.evolve_head = nn.Sequential(
            nn.Linear(2 * d, d // 2),
            nn.GELU(),
            nn.Linear(d // 2, 1),
        )
        self.non_slot_head = nn.Sequential(
            nn.Linear(3 * d, d),
            nn.GELU(),
            nn.Linear(d, 40),
        )

        # MaxN Value & KataGo auxiliary heads
        self.value_trunk = nn.Sequential(
            nn.Linear(3 * d, d),
            nn.GELU(),
            nn.Dropout(min(0.5, self.cfg.dropout * 2.0)),
        )
        self.win_head = nn.Linear(d, self.cfg.max_seats)         # relative [p_me, p_r1, p_r2, p_r3]
        self.score_diff_head = nn.Linear(d, self.cfg.max_seats)  # relative (pts - max_other) / 18
        self.rem_turns_head = nn.Linear(d, 1)                    # rem_turns / 100

    def forward(
        self,
        obs_global: torch.Tensor,
        obs_cards: torch.Tensor,
        legal_mask: torch.Tensor | None = None,
    ) -> dict[str, torch.Tensor]:
        # obs_global: [B, 176], obs_cards: [B, 26, 58]
        b = obs_global.shape[0]
        card_present = obs_cards[:, :, 0] > 0.5  # [B, 26] bool
        seat_active = obs_global[:, list(SEAT_ACTIVE_INDICES)] > 0.5  # [B, 4] bool

        g_tok = self.global_proj(obs_global).unsqueeze(1)  # [B, 1, D]
        c_tok = self.card_proj(obs_cards)                  # [B, 26, D]
        c_tok = c_tok * card_present.unsqueeze(-1).to(c_tok.dtype)

        x = torch.cat([g_tok, c_tok], dim=1)  # [B, 27, D]
        valid_mask = torch.cat(
            [torch.ones((b, 1), dtype=torch.bool, device=x.device), card_present],
            dim=1,
        )
        for blk in self.blocks:
            x = blk(x, valid_mask)
        x = self.final_ln(x)

        h_g = x[:, 0, :]     # [B, D]
        h_c = x[:, 1:, :]    # [B, 26, D]

        pres_f = card_present.unsqueeze(-1).to(h_c.dtype)
        denom = pres_f.sum(dim=1).clamp(min=1.0)
        h_mean = (h_c * pres_f).sum(dim=1) / denom
        h_max = h_c.masked_fill(~card_present.unsqueeze(-1), -1e4).max(dim=1).values
        has_any_card = (card_present.any(dim=1)).unsqueeze(-1).to(h_c.dtype)
        h_max = h_max * has_any_card

        pooled = torch.cat([h_g, h_mean, h_max], dim=-1)  # [B, 3D]

        # Structured 80-action policy logits
        hg_17 = h_g.unsqueeze(1).expand(-1, 17, -1)
        buy_logits = self.buy_head(torch.cat([h_c[:, 0:17, :], hg_17], dim=-1)).squeeze(-1)  # [B, 17]

        hg_12 = h_g.unsqueeze(1).expand(-1, 12, -1)
        res_logits = self.reserve_head(torch.cat([h_c[:, 0:12, :], hg_12], dim=-1)).squeeze(-1)  # [B, 12]

        evo_cards = torch.cat([h_c[:, 4:12, :], h_c[:, 14:17, :]], dim=1)  # [B, 11, D]
        hg_11 = h_g.unsqueeze(1).expand(-1, 11, -1)
        evo_logits = self.evolve_head(torch.cat([evo_cards, hg_11], dim=-1)).squeeze(-1)  # [B, 11]

        ns = self.non_slot_head(pooled)  # [B, 40]
        policy_logits = torch.cat(
            [buy_logits, res_logits, ns[:, :39], evo_logits, ns[:, 39:40]],
            dim=-1,
        )
        if legal_mask is not None:
            policy_logits = policy_logits.masked_fill(legal_mask == 0, -1e9)

        vh = self.value_trunk(pooled)
        raw_win_logits = self.win_head(vh)
        masked_win_logits = raw_win_logits.masked_fill(~seat_active, -1e9)
        win_probs = F.softmax(masked_win_logits, dim=-1)
        win_probs = win_probs * seat_active.to(win_probs.dtype)

        score_diff = self.score_diff_head(vh)  # [B, 4]
        rem_turns = self.rem_turns_head(vh).squeeze(-1)  # [B]

        return {
            "policy_logits": policy_logits,
            "win_logits": masked_win_logits,
            "win_probs": win_probs,
            "seat_active": seat_active,
            "score_diff": score_diff,
            "rem_turns": rem_turns,
        }

    def count_parameters(self) -> int:
        return sum(p.numel() for p in self.parameters())


def export_fp16_bundle(
    model: PokeZeroNet,
    out_dir: Path,
    golden_obs: tuple[np.ndarray, np.ndarray, np.ndarray] | None = None,
    stem: str = "pokezero_uni_v1",
) -> dict:
    """Exports model weights to compact PZ02 FP16 binary + manifest + .pt + golden vectors."""
    out_dir.mkdir(parents=True, exist_ok=True)
    model_cpu = PokeZeroNet(model.cfg).eval()
    model_cpu.load_state_dict({k: v.detach().cpu().float() for k, v in model.state_dict().items()})

    pt_path = out_dir / f"{stem}.pt"
    torch.save({"config": asdict(model.cfg), "state_dict": model_cpu.state_dict()}, pt_path)

    bin_path = out_dir / f"{stem}.fp16.bin"
    tensors_meta = []
    with bin_path.open("wb") as f:
        f.write(b"PZ02")  # magic header for unified 2P/3P/4P MaxN bundle
        sd = model_cpu.state_dict()
        # Write compact header: d_model, n_heads, n_layers, d_ff, global_dim, card_slots, card_dim, num_tensors
        f.write(
            struct.pack(
                "<8I",
                model.cfg.d_model,
                model.cfg.n_heads,
                model.cfg.n_layers,
                model.cfg.d_ff,
                model.cfg.global_dim,
                model.cfg.num_card_slots,
                model.cfg.card_feat_dim,
                len(sd),
            )
        )
        offset = 36
        for name, tensor in sd.items():
            arr_f16 = tensor.numpy().astype(np.float16)
            raw = arr_f16.tobytes()
            tensors_meta.append(
                {
                    "name": name,
                    "shape": list(tensor.shape),
                    "dtype": "float16",
                    "offset": offset,
                    "nbytes": len(raw),
                }
            )
            f.write(raw)
            offset += len(raw)

    manifest = {
        "format": "PZ02-fp16",
        "bin_file": bin_path.name,
        "pt_file": pt_path.name,
        "config": asdict(model.cfg),
        "param_count": model_cpu.count_parameters(),
        "fp16_bytes": bin_path.stat().st_size,
        "max_fp16_logit_err": 0.0,
        "max_fp16_value_err": 0.0,
        "tensors": tensors_meta,
    }
    (out_dir / "manifest.json").write_text(json.dumps(manifest, indent=2), encoding="utf-8")

    max_logit_err = 0.0
    max_val_err = 0.0
    if golden_obs is not None:
        g_np, c_np, m_np = golden_obs
        with torch.inference_mode():
            g_t = torch.from_numpy(g_np.astype(np.float32))
            c_t = torch.from_numpy(c_np.astype(np.float32))
            m_t = torch.from_numpy(m_np.astype(np.uint8))
            ref = model_cpu(g_t, c_t, m_t)

            model_rt = load_fp16_bundle(out_dir)
            rt = model_rt(g_t, c_t, m_t)

            valid = m_t > 0
            max_logit_err = float((ref["policy_logits"][valid] - rt["policy_logits"][valid]).abs().max().item())
            max_val_err = float((ref["win_probs"] - rt["win_probs"]).abs().max().item())

        golden_payload = {
            "count": int(g_np.shape[0]),
            "max_fp16_logit_err": max_logit_err,
            "max_fp16_value_err": max_val_err,
            "obs_global": g_np.tolist(),
            "obs_cards": c_np.tolist(),
            "legal_mask": m_np.tolist(),
            "ref_policy_logits": ref["policy_logits"].numpy().tolist(),
            "ref_win_probs": ref["win_probs"].numpy().tolist(),
            "fp16_policy_logits": rt["policy_logits"].numpy().tolist(),
            "fp16_win_probs": rt["win_probs"].numpy().tolist(),
        }
        (out_dir / "golden_eval_vectors.json").write_text(json.dumps(golden_payload), encoding="utf-8")

    manifest["max_fp16_logit_err"] = max_logit_err
    manifest["max_fp16_value_err"] = max_val_err
    (out_dir / "manifest.json").write_text(json.dumps(manifest, indent=2), encoding="utf-8")
    return manifest


def load_fp16_bundle(bundle_dir: Path) -> PokeZeroNet:
    manifest = json.loads((bundle_dir / "manifest.json").read_text(encoding="utf-8"))
    cfg = ModelConfig(**manifest["config"])
    model = PokeZeroNet(cfg).eval()
    bin_name = manifest.get("bin_file", "pokezero_uni_v1.fp16.bin")
    raw_bytes = (bundle_dir / bin_name).read_bytes()
    assert raw_bytes[:4] == b"PZ02", f"Expected PZ02 magic, got {raw_bytes[:4]!r}"
    sd = {}
    for meta in manifest["tensors"]:
        off = meta["offset"]
        nb = meta["nbytes"]
        arr = np.frombuffer(raw_bytes[off : off + nb], dtype=np.float16).reshape(meta["shape"])
        sd[meta["name"]] = torch.from_numpy(arr.astype(np.float32).copy())
    model.load_state_dict(sd)
    return model
