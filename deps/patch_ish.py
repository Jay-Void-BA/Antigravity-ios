#!/usr/bin/env python3
"""
Idempotent compatibility patches applied to deps/ish (OpenMinis/ish-arm64)
before compiling iOS static libraries and the native macOS rootfs builder:

1. kernel/uname.c: bound hostname copy with snprintf to prevent _FORTIFY_SOURCE
   aborts when host nodename exceeds 64 bytes (e.g. GitHub Actions macOS runners
   or long Unicode iOS device names).
2. asbestos/guest-arm64/gen.c:
   - ARMv8.3-A FEAT_LRCPC: LDAPR / LDAPRB / LDAPRH (used by Abseil/TCMalloc in agy)
   - ARMv8.4-A FEAT_LRCPC2: LDAPUR* / STLUR* unscaled immediate load-acquire/store-release
   - ARMv8.5-A SB speculation barrier (0xd50330ff)
"""

import os
import sys


def patch_uname(ish_dir: str) -> None:
    path = os.path.join(ish_dir, "kernel", "uname.c")
    with open(path, "r", encoding="utf-8") as f:
        src = f.read()

    old = "    strcpy(uts->hostname, hostname);"
    new = '    snprintf(uts->hostname, sizeof(uts->hostname), "%s", hostname);'
    if old in src:
        src = src.replace(old, new, 1)
        with open(path, "w", encoding="utf-8") as f:
            f.write(src)
        print("[patch_ish] Patched kernel/uname.c (bounded hostname copy)")
    elif new in src:
        print("[patch_ish] kernel/uname.c already patched")
    else:
        raise RuntimeError(f"Unexpected kernel/uname.c layout in {path}")


def patch_gen_c(ish_dir: str) -> None:
    path = os.path.join(ish_dir, "asbestos", "guest-arm64", "gen.c")
    with open(path, "r", encoding="utf-8") as f:
        src = f.read()

    changed = False

    # 1. ARMv8.5-A SB (Speculation Barrier, 0xd50330ff) alongside DMB/DSB/ISB
    sb_marker = "insn == 0xd50330ff"
    if sb_marker not in src:
        sb_anchor = '(insn & 0xfffff0ff) == 0xd50330df) {  // ISB'
        sb_replacement = (
            '(insn & 0xfffff0ff) == 0xd50330df ||  // ISB\n'
            '            insn == 0xd50330ff) {              // SB (ARMv8.5)'
        )
        if sb_anchor not in src:
            raise RuntimeError(f"Could not find ISB anchor in {path}")
        src = src.replace(sb_anchor, sb_replacement, 1)
        changed = True

    # 2. ARMv8.3-A LDAPR* (FEAT_LRCPC) + ARMv8.4-A LDAPUR*/STLUR* (FEAT_LRCPC2)
    lrcpc_marker = "FEAT_LRCPC"
    if lrcpc_marker not in src:
        lse_anchor = (
            "    // Atomic memory operations (LSE): LDADD/LDCLR/LDEOR/LDSET/LDUMAX/LDUMIN/LDSMAX/LDSMIN/SWP\n"
            "    // Encoding: size:111000:A:R:1:Rs:op:Rn:Rt (bits29-24=111000, bit21=1, bits11-10=00)\n"
            "    // A=acquire (bit23), R=release (bit22)\n"
            "    if ((insn & 0x3f200c00) == 0x38200000) {"
        )
        if lse_anchor not in src:
            raise RuntimeError(f"Could not find LSE anchor in {path}")

        lrcpc_code = """    // Load-Acquire RCpc Register (ARMv8.3-A FEAT_LRCPC): LDAPRB / LDAPRH / LDAPR
    // Encoding: size:111000:101:11111:1100:00:Rn:Rt
    // Must be matched before LSE atomics (which share bits29-24=111000, bit21=1, bits11-10=00).
    if ((insn & 0x3ffffc00) == 0x38bfc000) {
        uint32_t size = (insn >> 30) & 0x3;
        uint32_t rn = (insn >> 5) & 0x1f;
        uint32_t rt = insn & 0x1f;

        gen(state, (unsigned long) gadget_calc_addr_imm);
        gen(state, rn | (0ULL << 8));
        void (*load_gadget)(void) = NULL;
        switch (size) {
            case 0: load_gadget = gadget_load8; break;
            case 1: load_gadget = gadget_load16; break;
            case 2: load_gadget = gadget_load32; break;
            case 3: load_gadget = gadget_load64; break;
        }
        gen(state, (unsigned long) load_gadget);
        gen(state, (unsigned long) gadget_dmb);
        gen(state, (unsigned long) gadget_store_reg);
        gen(state, rt);
        return 1;
    }

    // Load-Acquire / Store-Release RCpc unscaled immediate (ARMv8.4-A FEAT_LRCPC2):
    // LDAPUR{B,H,SB,SH,SW} and STLUR{B,H}
    // Encoding: size:011001:0:opc:0:imm9:00:Rn:Rt
    if ((insn & 0x3f200c00) == 0x19000000) {
        uint32_t size = (insn >> 30) & 0x3;
        uint32_t opc = (insn >> 22) & 0x3;
        int32_t imm9 = (int32_t)((insn >> 12) & 0x1ff);
        if (imm9 & 0x100) imm9 |= ~0x1ff;
        uint32_t rn = (insn >> 5) & 0x1f;
        uint32_t rt = insn & 0x1f;

        if (opc == 0) {
            // STLUR{B,H}: DMB before + store
            void (*store_gadget)(void) = NULL;
            switch (size) {
                case 0: store_gadget = gadget_store8; break;
                case 1: store_gadget = gadget_store16; break;
                case 2: store_gadget = gadget_store32; break;
                case 3: store_gadget = gadget_store64; break;
            }
            gen(state, (unsigned long) gadget_load_reg);
            gen(state, rt);
            gen(state, (unsigned long) gadget_calc_addr_imm);
            gen(state, rn | ((int64_t)(int32_t)imm9 << 8));
            gen(state, (unsigned long) gadget_dmb);
            gen(state, (unsigned long) store_gadget);
            return 1;
        } else {
            // LDAPUR / LDAPURS: load + DMB after
            void (*load_gadget)(void) = NULL;
            if (opc == 1) {
                switch (size) {
                    case 0: load_gadget = gadget_load8; break;
                    case 1: load_gadget = gadget_load16; break;
                    case 2: load_gadget = gadget_load32; break;
                    case 3: load_gadget = gadget_load64; break;
                }
            } else if (opc == 2) {
                switch (size) {
                    case 0: load_gadget = gadget_load8_sx64; break;
                    case 1: load_gadget = gadget_load16_sx64; break;
                    case 2: load_gadget = gadget_load32_sx; break;
                    default: break;
                }
            } else if (opc == 3) {
                switch (size) {
                    case 0: load_gadget = gadget_load8_sx32; break;
                    case 1: load_gadget = gadget_load16_sx32; break;
                    default: break;
                }
            }
            if (!load_gadget) {
                gen_interrupt(state, INT_UNDEFINED);
                return 0;
            }
            gen(state, (unsigned long) gadget_calc_addr_imm);
            gen(state, rn | ((int64_t)(int32_t)imm9 << 8));
            gen(state, (unsigned long) load_gadget);
            gen(state, (unsigned long) gadget_dmb);
            gen(state, (unsigned long) gadget_store_reg);
            gen(state, rt);
            return 1;
        }
    }

"""
        src = src.replace(lse_anchor, lrcpc_code + lse_anchor, 1)
        changed = True

    if changed:
        with open(path, "w", encoding="utf-8") as f:
            f.write(src)
        print("[patch_ish] Patched asbestos/guest-arm64/gen.c (LDAPR/LDAPUR/STLUR/SB)")
    else:
        print("[patch_ish] asbestos/guest-arm64/gen.c already patched")


def main() -> None:
    if len(sys.argv) != 2:
        print(f"Usage: {sys.argv[0]} <path-to-deps/ish>", file=sys.stderr)
        sys.exit(2)
    ish_dir = sys.argv[1]
    patch_uname(ish_dir)
    patch_gen_c(ish_dir)


if __name__ == "__main__":
    main()
