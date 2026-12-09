import pytest
from garaga.curves import CURVES, CurveID
from garaga.points import G2Point
from garaga.starknet.tests_and_calldata_generators.signatures import EdDSA25519Signature


@pytest.mark.parametrize("curve_id", [CurveID.BN254, CurveID.BLS12_381])
def test_g2_prime_order_subgroup_matches_generic(curve_id: CurveID):
    inf = G2Point.infinity(curve_id)
    assert inf.is_in_prime_order_subgroup()

    gen = G2Point.get_nG(curve_id, 1)
    assert gen.is_in_prime_order_subgroup()
    assert gen.scalar_mul(17).is_in_prime_order_subgroup()

    for _ in range(3):
        out_pt = G2Point.gen_random_point_not_in_subgroup(curve_id)
        assert out_pt.is_on_curve()
        assert not out_pt.is_in_prime_order_subgroup_generic()
        assert not out_pt.is_in_prime_order_subgroup()

        r = CURVES[curve_id.value].n
        pure_cofactor = out_pt.scalar_mul(r)
        if not pure_cofactor.is_infinity():
            assert not pure_cofactor.is_in_prime_order_subgroup_generic()
            assert not pure_cofactor.is_in_prime_order_subgroup()


def test_eddsa_is_valid_rejects_unreduced_s_and_noncanonical_y():
    import json

    with open("tests/ed25519_test_vectors.json", "r") as f:
        vec0 = json.load(f)[0]

    sig = EdDSA25519Signature.from_json(vec0)
    assert sig.is_valid()

    unreduced_s = EdDSA25519Signature(
        Ry_twisted=sig.Ry_twisted,
        s=sig.s + CURVES[CurveID.ED25519.value].n,
        Py_twisted=sig.Py_twisted,
        msg=sig.msg,
    )
    assert not unreduced_s.is_valid()

    noncanonical_ry = EdDSA25519Signature(
        Ry_twisted=(2**255 - 16),
        s=sig.s,
        Py_twisted=sig.Py_twisted,
        msg=sig.msg,
    )
    assert not noncanonical_ry.is_valid()


@pytest.mark.parametrize(
    "vk_path,proof_path",
    [
        (
            "hydra/garaga/starknet/groth16_contract_generator/examples/vk_bn254.json",
            "hydra/garaga/starknet/groth16_contract_generator/examples/proof_bn254.json",
        ),
        (
            "hydra/garaga/starknet/groth16_contract_generator/examples/vk_bls.json",
            "hydra/garaga/starknet/groth16_contract_generator/examples/proof_bls.json",
        ),
    ],
)
def test_zero_public_input_groth16_rust_python_parity(vk_path: str, proof_path: str):
    import copy

    from garaga.starknet.groth16_contract_generator.calldata import (
        groth16_calldata_from_vk_and_proof,
    )
    from garaga.starknet.groth16_contract_generator.parsing_utils import (
        Groth16Proof,
        Groth16VerifyingKey,
    )

    vk = Groth16VerifyingKey.from_json(vk_path)
    proof = Groth16Proof.from_json(proof_path)

    vk0 = copy.deepcopy(vk)
    vk0.ic = [vk.ic[0].add(vk.ic[1].scalar_mul(proof.public_inputs[0]))]
    proof0 = copy.deepcopy(proof)
    proof0.public_inputs = []

    calldata_py = groth16_calldata_from_vk_and_proof(vk0, proof0, use_rust=False)
    calldata_rs = groth16_calldata_from_vk_and_proof(vk0, proof0, use_rust=True)
    assert calldata_py == calldata_rs
    # Empty Span<felt252> msm_hint is serialized at the end of full_proof_with_hints as [0].
    assert calldata_py[-1] == 0
