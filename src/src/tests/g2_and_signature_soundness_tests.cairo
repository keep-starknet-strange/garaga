use garaga::definitions::{ED25519, G1Point, G2Point, get_G, u384};
use garaga::ec::pairing::groth16::{Groth16Proof, Groth16ProofRaw, _groth16_get_vk_x};
use garaga::ec_ops_g2::{G2PointTrait, ec_mul};
use garaga::signatures::ecdsa::{
    ECDSASignature, ECDSASignatureWithHint, is_valid_ecdsa_signature_assuming_hash,
};
use garaga::signatures::eddsa_25519::{
    EdDSASignature, EdDSASignatureWithHint,
    decompress_edwards_pt_from_y_compressed_le_into_weirstrass_point, is_valid_eddsa_signature,
};
use garaga::signatures::schnorr::{
    SchnorrSignature, SchnorrSignatureWithHint, is_valid_schnorr_signature_assuming_hash,
};

#[test]
fn accept_bn254_g2_prime_subgroup_points() {
    let g2 = G2Point {
        x0: u384 {
            limb0: 0xf75edadd46debd5cd992f6ed,
            limb1: 0x426a00665e5c4479674322d4,
            limb2: 0x1800deef121f1e76,
            limb3: 0x0,
        },
        x1: u384 {
            limb0: 0x35a9e71297e485b7aef312c2,
            limb1: 0x7260bfb731fb5d25f1aa4933,
            limb2: 0x198e9393920d483a,
            limb3: 0x0,
        },
        y0: u384 {
            limb0: 0xc43d37b4ce6cc0166fa7daa,
            limb1: 0x4aab71808dcb408fe3d1e769,
            limb2: 0x12c85ea5db8c6deb,
            limb3: 0x0,
        },
        y1: u384 {
            limb0: 0x70b38ef355acdadcd122975b,
            limb1: 0xec9e99ad690c3395bc4b3133,
            limb2: 0x90689d0585ff075,
            limb3: 0x0,
        },
    };
    g2.assert_in_subgroup_excluding_infinity(0);
    let g2_mul = ec_mul(g2, 42, 0).unwrap();
    g2_mul.assert_in_subgroup_excluding_infinity(0);
}

#[test]
#[should_panic(expected: ('bn254 g2 pt not in subgroup',))]
fn reject_bn254_g2_out_of_subgroup_point() {
    let h = G2Point {
        x0: u384 {
            limb0: 0x95964f5db36565e14d3995ae,
            limb1: 0x95dfe5b9286869a80146e5be,
            limb2: 0x15bf7b9c4c1760f1,
            limb3: 0x0,
        },
        x1: u384 {
            limb0: 0x84c4c0b7c0c843778d3513eb,
            limb1: 0xc43f2e1a413e7d1827cde916,
            limb2: 0x3d809befbbce10d,
            limb3: 0x0,
        },
        y0: u384 {
            limb0: 0xc6b6d4cd81fa4ef64ef3e603,
            limb1: 0x7ae8fc7355e0efd0e1ebcc52,
            limb2: 0x1575626ac1279f4e,
            limb3: 0x0,
        },
        y1: u384 {
            limb0: 0xd077331bd109673c8793ac1f,
            limb1: 0x2bc891b9ca930739be6a8e42,
            limb2: 0x2ae04247e49aeba3,
            limb3: 0x0,
        },
    };
    assert!(h.is_on_curve_excluding_infinity(0));
    h.assert_in_subgroup_excluding_infinity(0);
}

#[test]
fn reject_g2_noncanonical_coordinates() {
    let non_canonical_bn254_g2 = G2Point {
        x0: u384 {
            limb0: 0x5fd0a56a82ff4973b20ff434,
            limb1: 0xfaba461cdfdd9cd6fec48d66,
            limb2: 0x48652d61f350be9f,
            limb3: 0x0,
        },
        x1: u384 {
            limb0: 0x35a9e71297e485b7aef312c2,
            limb1: 0x7260bfb731fb5d25f1aa4933,
            limb2: 0x198e9393920d483a,
            limb3: 0x0,
        },
        y0: u384 {
            limb0: 0xc43d37b4ce6cc0166fa7daa,
            limb1: 0x4aab71808dcb408fe3d1e769,
            limb2: 0x12c85ea5db8c6deb,
            limb3: 0x0,
        },
        y1: u384 {
            limb0: 0x70b38ef355acdadcd122975b,
            limb1: 0xec9e99ad690c3395bc4b3133,
            limb2: 0x90689d0585ff075,
            limb3: 0x0,
        },
    };
    assert!(!non_canonical_bn254_g2.is_on_curve_excluding_infinity(0));
    assert!(ec_mul(non_canonical_bn254_g2, 1, 0).is_none());
}

#[test]
fn reject_ed25519_noncanonical_y_unreduced_s_and_identity() {
    let non_canon_y: u256 = 0x7ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff0;
    let sqrt_hint: u256 = 0x68febfd42613608ef448af58b1ef28311c0d964bdd30bc07fef6e61f01ae05e2;
    assert!(
        decompress_edwards_pt_from_y_compressed_le_into_weirstrass_point(non_canon_y, sqrt_hint)
            .is_none(),
    );

    // Identity (0, 1) on Edwards must return None cleanly instead of panicking on 12 - 12*y = 0.
    assert!(decompress_edwards_pt_from_y_compressed_le_into_weirstrass_point(1, 0).is_none());

    // Negative-zero sign bit (x = 0 with sign bit 1) must be rejected per RFC 8032 Section 5.1.3.
    let neg_zero_sign_y: u256 = u256 { low: 2, high: 0x80000000000000000000000000000000 };
    assert!(
        decompress_edwards_pt_from_y_compressed_le_into_weirstrass_point(neg_zero_sign_y, 0)
            .is_none(),
    );

    // Unreduced s >= L must return false rather than panicking in msm_fake_glv.
    let public_key_y = u256 {
        low: 0x3a0764c9d3fe4bd5b70ab18201985ad7, high: 0x1a5107f7681a02af2523a6daf372e10e,
    };
    let ry_twisted = u256 {
        low: 0x8a826e80cce2869072ac60c3004356e5, high: 0x5501492265e073d874d9e5b81e7f8784,
    };
    let valid_s = u256 {
        low: 0x6bb4f91c70391ec6ac3ba3901582b85f, high: 0xb107a8e4341516524be5b59f0f55bd2,
    };
    let bad_sig = EdDSASignatureWithHint {
        signature: EdDSASignature {
            Ry_twisted: ry_twisted, s: valid_s + ED25519.n, msg: [].span(),
        },
        msm_hint: [].span(),
        sqrt_Rx_hint: u256 {
            low: 0x82324bd01ce6f3cf81ab44e62959c82a, high: 0x6218e309d40065fcc338b3127f468371,
        },
        sqrt_Px_hint: u256 {
            low: 0xc513d47253187c24b12786bd777645ce, high: 0x55d0e09a2b9d34292297e08d60d0f620,
        },
    };
    assert!(!is_valid_eddsa_signature(bad_sig, public_key_y));
}

#[test]
fn reject_schnorr_and_ecdsa_ed25519_small_order_forgeries() {
    let small_order_pk = G1Point {
        x: u384 {
            limb0: 0xe035a41c93a737a1ade43eb9,
            limb1: 0xeccbe0143e94516eaabd570c,
            limb2: 0x63009227b1e7ffbd,
            limb3: 0x0,
        },
        y: u384 { limb0: 0x0, limb1: 0x0, limb2: 0x0, limb3: 0x0 },
    };

    let forged_schnorr = SchnorrSignatureWithHint {
        signature: SchnorrSignature {
            rx: u384 {
                limb0: 0xd617c9aca55c89b025aef35,
                limb1: 0xf00b8f02f1c20618a9c13fdf,
                limb2: 0x2a78dd0fd02c0339,
                limb3: 0x0,
            },
            s: 1,
            e: 1,
        },
        msm_hint: array![
            0xd617c9aca55c89b025aef35, 0xf00b8f02f1c20618a9c13fdf, 0x2a78dd0fd02c0339, 0x0,
            0x807131659b7830f3f62c1d14, 0xbe483ba563798323cf6fd061, 0x29c644a5c71da22e, 0x0, 0x1,
            0x100000000000000000000000000000001, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0,
            0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x1, 0x1, 0xe035a41c93a737a1ade43eb9,
            0xeccbe0143e94516eaabd570c, 0x63009227b1e7ffbd, 0x0, 0x0, 0x0, 0x0, 0x0,
        ]
            .span(),
    };
    assert!(!is_valid_schnorr_signature_assuming_hash(forged_schnorr, small_order_pk, 4));

    let forged_ecdsa = ECDSASignatureWithHint {
        signature: ECDSASignature {
            rx: u384 {
                limb0: 0xd73c139d93a777bcadd8ee1d,
                limb1: 0xc1864ddcdb4edb85dc567c8b,
                limb2: 0x75e3142fed8c181,
                limb3: 0x0,
            },
            s: u256 {
                low: 0xae2529a51b2944ce6403108489f0987a, high: 0x2aaaaaaaaaaaaaaaaaaaaaaaaaaaaaa,
            },
            v: false,
            z: 0xdeadbeef,
        },
        msm_hint: array![
            0x631a86f6f3f1042621b03dd1, 0xc1864ddcdb4edb862fd26406, 0x475e3142fed8c181, 0x0,
            0xa90691108f586f615e66ff0d, 0xc8d685c888c836c5e083dc7b, 0x777d34ea9b97a472, 0x0, 0x6,
            0x100000000000000000000000000000001, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0,
            0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x5276f7aabe062394f6b4f9f960c510a,
            0x138aa1165756614fcd3607213c96054cb, 0xe035a41c93a737a1ade43eb9,
            0xeccbe0143e94516eaabd570c, 0x63009227b1e7ffbd, 0x0, 0x0, 0x0, 0x0, 0x0,
        ]
            .span(),
    };
    assert!(!is_valid_ecdsa_signature_assuming_hash(forged_ecdsa, small_order_pk, 4));
}

#[test]
fn test_zero_input_groth16_get_vk_x_accepts_empty_inputs_and_hint() {
    let g1 = get_G(0);
    let dummy_raw = Groth16ProofRaw {
        a: g1,
        b: G2Point {
            x0: u384 { limb0: 0, limb1: 0, limb2: 0, limb3: 0 },
            x1: u384 { limb0: 0, limb1: 0, limb2: 0, limb3: 0 },
            y0: u384 { limb0: 0, limb1: 0, limb2: 0, limb3: 0 },
            y1: u384 { limb0: 0, limb1: 0, limb2: 0, limb3: 0 },
        },
        c: g1,
    };
    let proof = Groth16Proof { raw: dummy_raw, public_inputs: [].span() };
    let vk_x = _groth16_get_vk_x(proof, [g1].span(), [].span(), 0);
    assert!(vk_x == g1);
}

#[test]
#[should_panic(expected: ('Invalid public inputs',))]
fn reject_zero_input_groth16_extra_public_inputs() {
    let g1 = get_G(0);
    let dummy_raw = Groth16ProofRaw {
        a: g1,
        b: G2Point {
            x0: u384 { limb0: 0, limb1: 0, limb2: 0, limb3: 0 },
            x1: u384 { limb0: 0, limb1: 0, limb2: 0, limb3: 0 },
            y0: u384 { limb0: 0, limb1: 0, limb2: 0, limb3: 0 },
            y1: u384 { limb0: 0, limb1: 0, limb2: 0, limb3: 0 },
        },
        c: g1,
    };
    let proof = Groth16Proof { raw: dummy_raw, public_inputs: [1_u256].span() };
    let _ = _groth16_get_vk_x(proof, [g1].span(), [].span(), 0);
}

#[test]
#[should_panic(expected: ('Invalid public inputs',))]
fn reject_zero_input_groth16_nonempty_msm_hint() {
    let g1 = get_G(0);
    let dummy_raw = Groth16ProofRaw {
        a: g1,
        b: G2Point {
            x0: u384 { limb0: 0, limb1: 0, limb2: 0, limb3: 0 },
            x1: u384 { limb0: 0, limb1: 0, limb2: 0, limb3: 0 },
            y0: u384 { limb0: 0, limb1: 0, limb2: 0, limb3: 0 },
            y1: u384 { limb0: 0, limb1: 0, limb2: 0, limb3: 0 },
        },
        c: g1,
    };
    let proof = Groth16Proof { raw: dummy_raw, public_inputs: [].span() };
    let _ = _groth16_get_vk_x(proof, [g1].span(), [1].span(), 0);
}
