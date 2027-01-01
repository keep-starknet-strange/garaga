#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

echo "----------------------------------------"

get_target_dir() {
    local contract_folder_path=$1
    local abs_contract_path="$PROJECT_ROOT/src/contracts/$contract_folder_path"
    local metadata
    local target_dir

    metadata=$(cd "$abs_contract_path" && scarb --quiet metadata --format-version 1 2>/dev/null) || return 1
    [[ -n "$metadata" ]] || return 1

    target_dir=$(echo "$metadata" | jq -r '.target_dir' 2>/dev/null) || return 1
    [[ -n "$target_dir" && "$target_dir" != "null" ]] || return 1

    if [[ "$target_dir" == */ ]]; then
        echo "${target_dir}dev"
    else
        echo "${target_dir}/dev"
    fi
}

check_contract_build_and_libfuncs() {
    local contract_dir=$1
    local expect_v2=${2:-1}
    local expect_casm=${3:-1}
    local target_dir
    local abs_contract_path="$PROJECT_ROOT/src/contracts/$contract_dir"
    local pkg_name
    pkg_name=$(basename "$contract_dir")

    target_dir=$(get_target_dir "$contract_dir") || {
        echo "Error: Could not determine target directory for $contract_dir" >&2
        return 1
    }

    (cd "$abs_contract_path" && scarb build)

    local contract_classes=()
    while IFS= read -r -d '' f; do
        contract_classes+=("$f")
    done < <(find "$target_dir" -maxdepth 1 -type f -name "${pkg_name}_*.contract_class.json" -print0 2>/dev/null | sort -z)

    if [[ ${#contract_classes[@]} -eq 0 ]]; then
        echo "Error: Sierra contract class JSON not found for $contract_dir in $target_dir" >&2
        return 1
    fi

    # Starknet selector encodings (starknet_keccak) of >31-byte generic libfunc IDs in sierra_program:
    local sel_v1_limbs="0x3ec1c84a1511eed894537833882a965abdddafab0d627a3ee76e01e6b57f37a"
    local sel_v1_single="0x1d1238f44227bdf67f367571e4dec83368c54054d98ccf71a67381f7c51f1c4"
    local sel_v2_limbs="0x3a6c0b9e3ce23dd3a483ed4b737656f2a10a22a6da4165ace5176f20dd3537e"

    for cc_file in "${contract_classes[@]}"; do
        local sierra_ver
        sierra_ver=$(jq -r '.sierra_program[0:3] | join(".")' "$cc_file")
        if [[ "$sierra_ver" != "0x1.0xa.0x0" ]]; then
            echo "Error: Expected Sierra 1.10.0 (0x1.0xa.0x0) in $cc_file, got $sierra_ver" >&2
            return 1
        fi
        local cc_deprecated_count
        cc_deprecated_count=$(jq --arg s1 "$sel_v1_limbs" --arg s2 "$sel_v1_single" '[.sierra_program[] | select(. == $s1 or . == $s2)] | length' "$cc_file")
        if [[ "$cc_deprecated_count" != "0" ]]; then
            echo "Error: Deprecated Sierra <1.10 circuit guarantee libfunc selector found in $cc_file" >&2
            return 1
        fi
        if [[ "$expect_v2" == "1" ]]; then
            local cc_v2_count
            cc_v2_count=$(jq --arg s "$sel_v2_limbs" '[.sierra_program[] | select(. == $s)] | length' "$cc_file")
            if [[ "$cc_v2_count" -le 0 ]]; then
                echo "Error: Expected u96_limbs_less_than_guarantee_verify_v2 selector in $cc_file" >&2
                return 1
            fi
        fi
    done

    local lib_sierra="$target_dir/${pkg_name}.sierra.json"
    if [[ -f "$lib_sierra" ]]; then
        local deprecated_count
        deprecated_count=$(jq '[.libfunc_declarations[]?.long_id.generic_id | select(. == "u96_limbs_less_than_guarantee_verify" or . == "u96_single_limb_less_than_guarantee_verify")] | length' "$lib_sierra")
        if [[ "$deprecated_count" != "0" ]]; then
            echo "Error: Deprecated Sierra <1.10 circuit guarantee libfunc found in $lib_sierra" >&2
            return 1
        fi
        if [[ "$expect_v2" == "1" ]]; then
            local v2_count
            v2_count=$(jq '[.libfunc_declarations[]?.long_id.generic_id | select(. == "u96_limbs_less_than_guarantee_verify_v2")] | length' "$lib_sierra")
            if [[ "$v2_count" -le 0 ]]; then
                echo "Error: Expected u96_limbs_less_than_guarantee_verify_v2 in $lib_sierra" >&2
                return 1
            fi
        fi
    fi

    if [[ "$expect_casm" == "1" ]]; then
        local max_bytecode_size=81290
        local compiled_files=()
        while IFS= read -r -d '' f; do
            compiled_files+=("$f")
        done < <(find "$target_dir" -maxdepth 1 -type f -name "${pkg_name}_*.compiled_contract_class.json" -print0 2>/dev/null | sort -z)

        if [[ ${#compiled_files[@]} -eq 0 ]]; then
            echo "Error: Compiled CASM contract class JSON not found for $contract_dir in $target_dir" >&2
            return 1
        fi

        for compiled_file in "${compiled_files[@]}"; do
            local bytecode_length
            bytecode_length=$(jq '.bytecode | length' "$compiled_file")
            if [[ -z "$bytecode_length" || "$bytecode_length" == "null" ]]; then
                echo "Error: Could not read bytecode length from $compiled_file" >&2
                return 1
            fi
            if [[ "$bytecode_length" -gt "$max_bytecode_size" ]]; then
                echo "Error: Bytecode length $bytecode_length exceeds Starknet limit $max_bytecode_size in $compiled_file" >&2
                return 1
            fi
            python3 "$PROJECT_ROOT/tools/make/validate_casm_class.py" "$compiled_file"
            echo -e "\e[32mBytecode length [$contract_dir :: $(basename "$compiled_file")] = $bytecode_length (sequencer CASM validation OK)\e[0m"
        done
    else
        echo -e "\e[32mSierra 1.10.0 verified [$contract_dir] (${#contract_classes[@]} contract classes)\e[0m"
    fi
    echo "----------------------------------------"
}

circuit_contracts=(
    "autogenerated/groth16_example_bn254"
    "autogenerated/groth16_example_bls12_381"
    "autogenerated/noir_ultra_keccak_zk_honk_example"
    "autogenerated/noir_ultra_keccak_zk_honk_memory"
    "autogenerated/noir_ultra_keccak_zk_honk_mutator_set"
    "autogenerated/noir_ultra_keccak_zk_honk_recursive"
    "autogenerated/risc0_verifier_bn254"
    "autogenerated/sp1_verifier_bn254"
    "universal_ecip"
    "drand_quicknet"
)

for contract in "${circuit_contracts[@]}"; do
    check_contract_build_and_libfuncs "$contract" 1 1
done

check_contract_build_and_libfuncs "drand_decrypt_quicknet" 0 1
check_contract_build_and_libfuncs "mutator_set" 0 0
check_contract_build_and_libfuncs "risc0_sample_app/fibonacci_sequencer" 0 1
