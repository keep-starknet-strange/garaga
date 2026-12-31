use garaga::definitions::{BN254, G1Point, G1PointZero, u384};
use super::{
    G1Point256, HonkScalarMulHint, aggregate_pairing_accumulator, decode_accumulator_coordinate,
    decode_accumulator_point, honk_scalar_mul,
};

#[test]
fn default_accumulator_preserves_the_outer_pair() {
    let zero = G1PointZero::zero();
    let (lhs, rhs) = aggregate_pairing_accumulator(
        array![0, 0, 0, 0, 0, 0, 0, 0].span(), zero, zero, array![].span(),
    );
    assert_eq!(lhs, zero);
    assert_eq!(rhs, zero);
}

#[test]
#[should_panic]
fn reject_default_accumulator_with_hints() {
    let zero = G1PointZero::zero();
    aggregate_pairing_accumulator(
        array![0, 0, 0, 0, 0, 0, 0, 0].span(), zero, zero, array![1].span(),
    );
}

#[test]
#[should_panic]
fn reject_mixed_infinity_accumulator() {
    let zero = G1PointZero::zero();
    aggregate_pairing_accumulator(
        array![1, 0, 2, 0, 0, 0, 0, 0].span(),
        zero,
        zero,
        array![0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0].span(),
    );
}

#[test]
#[should_panic]
fn reject_noncanonical_reconstructed_coordinate() {
    // The low limb is bounded, but the reconstructed coordinate equals Fp.
    decode_accumulator_point(
        array![0x5d97816a916871ca8d3c208c16d87cfd47, 0x30644e72e131a029b85045b6818158, 2, 0].span(),
    );
}

#[test]
#[should_panic]
fn reject_oversized_low_accumulator_limb() {
    decode_accumulator_coordinate(0x10000000000000000000000000000000000, 0);
}

#[test]
#[should_panic]
fn reject_oversized_high_accumulator_limb() {
    decode_accumulator_coordinate(0, 0x1000000000000000000000000000000);
}

#[test]
#[should_panic(expected: ('GLV denominator is zero',))]
fn reject_honk_scalar_mul_zero_glv_hint() {
    let p = G1Point {
        x: u384 {
            limb0: 0x5c724369afbc772d02aed58e,
            limb1: 0x2cd3bc838c66439a3d6160b,
            limb2: 0x72f26b55fb56be1,
            limb3: 0,
        },
        y: u384 {
            limb0: 0x772ca79c580e121ca148fe75,
            limb1: 0xce2f55e418ca01b3d6d1014b,
            limb2: 0x2884b1dc4e84e30f,
            limb3: 0,
        },
    };
    let s = u384 { limb0: 0x12345678, limb1: 0x9abcdef, limb2: 0x42, limb3: 0 };
    let hint = HonkScalarMulHint { Q: G1Point256 { x: 1, y: 2 }, u1: 0, u2: 0, v1: 0, v2: 0 };
    let _ = honk_scalar_mul(p, s, hint);
}

#[test]
#[should_panic(expected: ('point not on curve',))]
fn reject_honk_scalar_mul_noncanonical_q_coordinate() {
    let fp: u256 = 0x30644e72e131a029b85045b68181585d97816a916871ca8d3c208c16d87cfd47;
    let s = u384 { limb0: 2, limb1: 0, limb2: 0, limb3: 0 };
    // [2]G on BN254 with x shifted by +Fp (< 2^256).
    let two_g_x: u256 = 0x030644e72e131a029b85045b68181585d97816a916871ca8d3c208c16d87cfd3;
    let two_g_y: u256 = 0x15ed738c0e0a7c92e7845f96b2ae9c0a68a6a449e3538fc7ff3ebf7a5a18a2c4;
    let sign: felt252 = 0x100000000000000000000000000000000;
    let hint = HonkScalarMulHint {
        Q: G1Point256 { x: two_g_x + fp, y: two_g_y }, u1: sign + 2, u2: 0, v1: 1, v2: 0,
    };
    let _ = honk_scalar_mul(BN254.G, s, hint);
}
