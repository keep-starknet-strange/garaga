#!/usr/bin/env python3
"""Validate compiled CASM contract classes against Starknet sequencer limits."""

from __future__ import annotations

import json
import sys
from pathlib import Path

MAX_BYTECODE_SIZE = 81290
MAX_AP_UPDATE = 1 << 27
MAX_U128 = (1 << 128) - 1


def _decode_offset(offset: int) -> int:
    return (offset & 0xFFFF) - 0x8000


def decode_instruction(encoded: int) -> tuple[str, str, int] | None:
    """Port of cairo_vm::vm::decoding::decoder::decode_instruction."""
    if encoded < 0 or encoded > MAX_U128:
        return None

    off0 = _decode_offset(encoded & 0xFFFF)
    off1 = _decode_offset((encoded >> 16) & 0xFFFF)
    off2 = _decode_offset((encoded >> 32) & 0xFFFF)

    flags = encoded >> 48
    dst_reg_num = flags & 0x0001
    op0_reg_num = (flags >> 1) & 0x0001
    op1_src_num = (flags >> 2) & 0x0007
    res_logic_num = (flags >> 5) & 0x0003
    pc_update_num = (flags >> 7) & 0x0007
    ap_update_num = (flags >> 10) & 0x0003
    opcode_num = (flags >> 12) & 0x0007
    opcode_extension_num = encoded >> 63

    if op1_src_num not in (0, 1, 2, 4):
        return None
    if pc_update_num not in (0, 1, 2, 4):
        return None

    is_jnz = pc_update_num == 4
    if is_jnz:
        if res_logic_num != 0:
            return None
    elif res_logic_num not in (0, 1, 2):
        return None

    if opcode_num not in (0, 1, 2, 4):
        return None
    if opcode_extension_num not in (0, 1, 2, 3):
        return None

    if opcode_extension_num in (1, 2):
        blake_valid = (
            opcode_num == 0
            and op1_src_num in (2, 4)
            and not is_jnz
            and res_logic_num == 0
            and pc_update_num == 0
            and ap_update_num in (0, 2)
        )
        if not blake_valid:
            return None

    if opcode_extension_num == 3:
        qm31_valid = (
            not is_jnz
            and res_logic_num in (1, 2)
            and op1_src_num != 0
            and pc_update_num == 0
            and opcode_num == 4
            and ap_update_num in (0, 2)
        )
        if not qm31_valid:
            return None

    if opcode_num == 1:
        if ap_update_num != 0:
            return None
        ap_update = "Add2"
    else:
        if ap_update_num == 0:
            ap_update = "Regular"
        elif ap_update_num == 1:
            ap_update = "Add"
        elif ap_update_num == 2:
            ap_update = "Add1"
        else:
            return None

    if opcode_num == 1:
        if (
            off0 != 0
            or off1 != 1
            or ap_update != "Add2"
            or dst_reg_num != 0
            or op0_reg_num != 0
        ):
            return None
    elif opcode_num == 2:
        if (
            off0 != -2
            or off2 != -1
            or dst_reg_num != 1
            or op1_src_num != 2
            or is_jnz
            or res_logic_num != 0
            or pc_update_num != 1
        ):
            return None

    op1_addr = "Imm" if op1_src_num == 1 else "Other"
    size = 2 if op1_src_num == 1 else 1
    return (ap_update, op1_addr, size)


def validate_bytecode_words(
    bytecode: list[int], max_bytecode_size: int = MAX_BYTECODE_SIZE
) -> None:
    """Port of apollo_compile_to_casm::compiler::validate_compiled_class."""
    if len(bytecode) > max_bytecode_size:
        raise ValueError(
            f"Bytecode length {len(bytecode)} exceeds Starknet limit {max_bytecode_size}"
        )

    word_index = 0
    total = len(bytecode)
    while word_index < total:
        instruction = decode_instruction(bytecode[word_index])
        if instruction is None:
            word_index += 1
            continue
        ap_update, op1_addr, size = instruction
        if ap_update == "Add" and op1_addr == "Imm" and word_index + 1 < total:
            immediate = bytecode[word_index + 1]
            if immediate < 0 or immediate > MAX_AP_UPDATE:
                raise ValueError(
                    f"The compiled class exceeds a supported limit at word {word_index}: "
                    f"word={hex(bytecode[word_index])} immediate={hex(immediate)} "
                    f"(max {hex(MAX_AP_UPDATE)})"
                )
        word_index += size


def validate_compiled_class_file(
    path: str | Path, max_bytecode_size: int = MAX_BYTECODE_SIZE
) -> int:
    data = json.loads(Path(path).read_text())
    bytecode = [int(word, 16) for word in data["bytecode"]]
    validate_bytecode_words(bytecode, max_bytecode_size=max_bytecode_size)
    return len(bytecode)


def main(argv: list[str]) -> int:
    if not argv:
        print(
            "Usage: validate_casm_class.py <compiled_contract_class.json>...",
            file=sys.stderr,
        )
        return 2
    for raw_path in argv:
        path = Path(raw_path)
        try:
            validate_compiled_class_file(path)
        except Exception as exc:
            print(f"Error validating {path}: {exc}", file=sys.stderr)
            return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
