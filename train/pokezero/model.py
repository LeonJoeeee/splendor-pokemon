"""PokeZeroNet: Slot-Group-Equivariant Pre-LN Set-Transformer (~600K params).

Architecture highlights:
- Token 0: global public state projection (112 -> d_model)
- Tokens 1..20: 20 card entity slots (50 -> d_model) with ZERO slot-index positional
  encoding (slot group is already one-hot encoded inside card_feat[1..8]), giving
  exact 4!^3 * 3!^2 = 497,664x permutation equivariance by construction!
- Empty card slots (present == 0) are masked out in both self-attention and pooling.
- Structured 80-action policy head:
  * Buy (0..16): shared MLP over [h_card[0:17], h_global]
  * ReserveBoard (17..28): shared MLP over [h_card[0:12], h_global]
  * EvolveBoard (68..75) & EvolveReserved (76..78): shared MLP over [h_card[4:12, 14:17], h_global]
  * Non-slot actions (ReserveDeck 29..31, TakeThree 32..56, TakeTwo 57..61,
    DiscardOne 62..67, EndTurn 79): MLP over [h_global, mean(h_cards), max(h_cards)]
- Outcome Value Head: 3-class W/D/L logits -> scalar v = P(win) - P(loss) in [-1, 1]
- KataGo Auxiliary Heads: final score diff + remaining turns (for dense training signal).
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

from .cpp_bridge import CARD_FEAT_DIM, GLOBAL_DIM, NUM_ACTIONS, NUM_CARD_SLOTS


@dataclass
class ModelConfig:
    global_dim: int = GLOBAL_DIM
    card_feat_dim: int = CARD_FEAT_DIM
    num_card_slots: int = NUM_CARD_SLOTS
    num_actions: int = NUM_ACTIONS
    d_model: int = 128
    n_heads: int = 4
    n_layers: int = 4
    d_ff: int = 256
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
        # x: [B, 21, D], key_valid_mask: [B, 21] bool (True = valid token)
        b, s, d = x.shape
        h = self.ln1(x)
        qkv = self.qkv(h).view(b, s, 3, self.n_heads, self.head_dim)
        q, k, v = qkv.unbind(dim=2)  # each [B, S, H, Dh]
        q = q.transpose(1, 2)  # [B, H, S, Dh]
        k = k.transpose(1, 2)
        v = v.transpose(1, 2)

        # Build additive attention mask [B, 1, 1, S] so padded empty slots are never attended to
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

        # Shared slot-equivariant policy heads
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
        # Non-slot actions: ReserveDeck(3) + TakeThree(25) + TakeTwo(5) + DiscardOne(6) + EndTurn(1) = 40
        self.non_slot_head = nn.Sequential(
            nn.Linear(3 * d, d),
            nn.GELU(),
            nn.Linear(d, 40),
        )

        # Value & KataGo auxiliary heads (from global + pooled present cards)
        self.value_trunk = nn.Sequential(
            nn.Linear(3 * d, d),
            nn.GELU(),
            nn.Dropout(min(0.5, self.cfg.dropout * 2.0)),
        )
        self.wdl_head = nn.Linear(d, 3)       # [win, draw, loss]
        self.score_diff_head = nn.Linear(d, 1)  # (my_pts - opp_pts) / 18
        self.rem_turns_head = nn.Linear(d, 1)   # rem_turns / 60

    def forward(
        self,
        obs_global: torch.Tensor,
        obs_cards: torch.Tensor,
        legal_mask: torch.Tensor | None = None,
    ) -> dict[str, torch.Tensor]:
        # obs_global: [B, 112], obs_cards: [B, 20, 50]
        b = obs_global.shape[0]
        card_present = obs_cards[:, :, 0] > 0.5  # [B, 20] bool

        g_tok = self.global_proj(obs_global).unsqueeze(1)  # [B, 1, D]
        c_tok = self.card_proj(obs_cards)                  # [B, 20, D]
        c_tok = c_tok * card_present.unsqueeze(-1).to(c_tok.dtype)

        x = torch.cat([g_tok, c_tok], dim=1)  # [B, 21, D]
        valid_mask = torch.cat(
            [torch.ones((b, 1), dtype=torch.bool, device=x.device), card_present],
            dim=1,
        )
        for blk in self.blocks:
            x = blk(x, valid_mask)
        x = self.final_ln(x)

        h_g = x[:, 0, :]     # [B, D]
        h_c = x[:, 1:, :]    # [B, 20, D]

        # Permutation-invariant masked mean & max pool over present cards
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

        ns = self.non_slot_head(pooled)  # [B, 40]: [0:3]=ResDeck, [3:28]=Take3, [28:33]=Take2, [33:39]=Disc, [39:40]=EndTurn

        # Assemble exact 80-action layout:
        # 0..16 Buy | 17..28 ResBoard | 29..67 NonSlot(39) | 68..78 Evolve(11) | 79 EndTurn(1)
        policy_logits = torch.cat(
            [buy_logits, res_logits, ns[:, :39], evo_logits, ns[:, 39:40]],
            dim=-1,
        )
        if legal_mask is not None:
            policy_logits = policy_logits.masked_fill(legal_mask == 0, -1e9)

        vh = self.value_trunk(pooled)
        wdl_logits = self.wdl_head(vh)
        wdl_probs = F.softmax(wdl_logits, dim=-1)
        value = wdl_probs[:, 0] - wdl_probs[:, 2]  # P(win) - P(loss) in [-1, 1]
        score_diff = self.score_diff_head(vh).squeeze(-1)
        rem_turns = self.rem_turns_head(vh).squeeze(-1)

        return {
            "policy_logits": policy_logits,
            "wdl_logits": wdl_logits,
            "value": value,
            "score_diff": score_diff,
            "rem_turns": rem_turns,
        }

    def count_parameters(self) -> int:
        return sum(p.numel() for p in self.parameters())


def export_fp16_bundle(
    model: PokeZeroNet,
    out_dir: Path,
    golden_obs: tuple[np.ndarray, np.ndarray, np.ndarray] | None = None,
) -> dict:
    """Exports model weights to compact FP16 binary + manifest + .pt + golden vectors."""
    out_dir.mkdir(parents=True, exist_ok=True)
    model_cpu = PokeZeroNet(model.cfg).eval()
    model_cpu.load_state_dict({k: v.detach().cpu().float() for k, v in model.state_dict().items()})

    # 1. Save full FP32 PyTorch checkpoint
    pt_path = out_dir / "pokezero_2p_v1.pt"
    torch.save({"config": asdict(model.cfg), "state_dict": model_cpu.state_dict()}, pt_path)

    # 2. Save compact FP16 flat binary (mobile-ready, zero framework dependency)
    bin_path = out_dir / "pokezero_2p_v1.fp16.bin"
    tensors_meta = []
    offset = 0
    with bin_path.open("wb") as f:
        f.write(b"PZ01")  # magic header
        sd = model_cpu.state_dict()
        f.write(struct.pack("<I", len(sd)))
        offset = 8
        for name, tensor in sd.items():
            arr_f16 = tensor.numpy().astype(np.float16)
            raw = arr_f16.tobytes()
            tensors_meta.append({
                "name": name,
                "shape": list(tensor.shape),
                "dtype": "float16",
                "offset": offset,
                "nbytes": len(raw),
            })
            f.write(raw)
            offset += len(raw)

    # 3. Write initial manifest.json so load_fp16_bundle can roundtrip-verify from disk
    manifest = {
        "format": "PZ01-fp16",
        "config": asdict(model.cfg),
        "param_count": model_cpu.count_parameters(),
        "fp16_bytes": bin_path.stat().st_size,
        "max_fp16_logit_err": 0.0,
        "max_fp16_value_err": 0.0,
        "onnx_exported": False,
        "tensors": tensors_meta,
    }
    (out_dir / "manifest.json").write_text(json.dumps(manifest, indent=2), encoding="utf-8")

    # 4. Verify FP16 roundtrip accuracy & write golden forward test vectors
    max_logit_err = 0.0
    max_val_err = 0.0
    if golden_obs is not None:
        g_np, c_np, m_np = golden_obs
        with torch.inference_mode():
            g_t = torch.from_numpy(g_np.astype(np.float32))
            c_t = torch.from_numpy(c_np.astype(np.float32))
            m_t = torch.from_numpy(m_np.astype(np.uint8))
            ref = model_cpu(g_t, c_t, m_t)

            # Reconstruct FP32 model strictly from the exported FP16 binary file!
            model_rt = load_fp16_bundle(out_dir)
            rt = model_rt(g_t, c_t, m_t)

            valid = m_t > 0
            max_logit_err = float((ref["policy_logits"][valid] - rt["policy_logits"][valid]).abs().max().item())
            max_val_err = float((ref["value"] - rt["value"]).abs().max().item())

        golden_path = out_dir / "golden_eval_vectors.json"
        golden_payload = {
            "count": int(g_np.shape[0]),
            "max_fp16_logit_err": max_logit_err,
            "max_fp16_value_err": max_val_err,
            "obs_global": g_np.tolist(),
            "obs_cards": c_np.tolist(),
            "legal_mask": m_np.tolist(),
            "ref_policy_logits": ref["policy_logits"].numpy().tolist(),
            "ref_value": ref["value"].numpy().tolist(),
            "fp16_policy_logits": rt["policy_logits"].numpy().tolist(),
            "fp16_value": rt["value"].numpy().tolist(),
        }
        golden_path.write_text(json.dumps(golden_payload), encoding="utf-8")

    manifest["max_fp16_logit_err"] = max_logit_err
    manifest["max_fp16_value_err"] = max_val_err

    # 5. Best-effort ONNX export (skipped gracefully if onnx/onnxscript not installed)
    onnx_exported = False
    try:
        onnx_path = out_dir / "pokezero_2p_v1.onnx"
        dummy_g = torch.zeros((1, model.cfg.global_dim), dtype=torch.float32)
        dummy_c = torch.zeros((1, model.cfg.num_card_slots, model.cfg.card_feat_dim), dtype=torch.float32)
        dummy_m = torch.ones((1, model.cfg.num_actions), dtype=torch.uint8)

        class _OnnxWrapper(nn.Module):
            def __init__(self, net: PokeZeroNet) -> None:
                super().__init__()
                self.net = net

            def forward(self, g: torch.Tensor, c: torch.Tensor, m: torch.Tensor):
                out = self.net(g, c, m)
                return out["policy_logits"], out["value"]

        torch.onnx.export(
            _OnnxWrapper(model_cpu),
            (dummy_g, dummy_c, dummy_m),
            str(onnx_path),
            input_names=["obs_global", "obs_cards", "legal_mask"],
            output_names=["policy_logits", "value"],
            dynamic_axes={
                "obs_global": {0: "batch"},
                "obs_cards": {0: "batch"},
                "legal_mask": {0: "batch"},
                "policy_logits": {0: "batch"},
                "value": {0: "batch"},
            },
            opset_version=17,
        )
        onnx_exported = True
    except Exception:
        onnx_exported = False

    manifest["onnx_exported"] = onnx_exported
    (out_dir / "manifest.json").write_text(json.dumps(manifest, indent=2), encoding="utf-8")
    return manifest


def load_fp16_bundle(bundle_dir: Path) -> PokeZeroNet:
    manifest = json.loads((bundle_dir / "manifest.json").read_text(encoding="utf-8"))
    cfg = ModelConfig(**manifest["config"])
    model = PokeZeroNet(cfg).eval()
    raw_bytes = (bundle_dir / "pokezero_2p_v1.fp16.bin").read_bytes()
    assert raw_bytes[:4] == b"PZ01"
    sd = {}
    for meta in manifest["tensors"]:
        off = meta["offset"]
        nb = meta["nbytes"]
        arr = np.frombuffer(raw_bytes[off : off + nb], dtype=np.float16).reshape(meta["shape"])
        sd[meta["name"]] = torch.from_numpy(arr.astype(np.float32).copy())
    model.load_state_dict(sd)
    return model
