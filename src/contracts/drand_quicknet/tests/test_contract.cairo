use drand_quicknet::drand_verifier::{IDrandQuicknetDispatcher, IDrandQuicknetDispatcherTrait};
use garaga::definitions::BLS12_381;
use snforge_std::fs::{FileTrait, read_txt};
use snforge_std::{ContractClassTrait, DeclareResultTrait, declare};

fn deploy_verifier() -> IDrandQuicknetDispatcher {
    let contract = declare("DrandQuicknet").unwrap().contract_class();
    let (contract_address, _) = contract.deploy(@array![]).unwrap();
    IDrandQuicknetDispatcher { contract_address }
}

#[test]
fn test_verify_round_and_idempotent_replay() {
    let dispatcher = deploy_verifier();

    assert_eq!(dispatcher.get_randomness_for_round(1), Result::Err('Round not verified yet'));

    let r1_file = FileTrait::new("tests/round1_calldata.txt");
    let r1_calldata = read_txt(@r1_file);
    assert_eq!(dispatcher.verify_round(r1_calldata.span()), Result::Ok(1));

    let sig1 = dispatcher.get_signature_for_round(1).unwrap();
    let rand1 = dispatcher.get_randomness_for_round(1).unwrap();

    // Replaying the exact same valid round proof must succeed idempotently.
    assert_eq!(dispatcher.verify_round(r1_calldata.span()), Result::Ok(1));
    assert_eq!(dispatcher.get_signature_for_round(1).unwrap(), sig1);
    assert_eq!(dispatcher.get_randomness_for_round(1).unwrap(), rand1);

    let r2_file = FileTrait::new("tests/round2_calldata.txt");
    let r2_calldata = read_txt(@r2_file);
    assert_eq!(dispatcher.verify_round(r2_calldata.span()), Result::Ok(2));
    assert!(dispatcher.get_randomness_for_round(2).unwrap() != rand1);
}

#[test]
fn reject_round_zero_and_trailing_calldata() {
    let dispatcher = deploy_verifier();
    let r1_file = FileTrait::new("tests/round1_calldata.txt");
    let r1_calldata = read_txt(@r1_file);

    let mut round_zero = array![0];
    for i in 1..r1_calldata.len() {
        round_zero.append(*r1_calldata.at(i));
    }
    assert_eq!(dispatcher.verify_round(round_zero.span()), Result::Err('Invalid round number'));

    let mut trailing = array![];
    for i in 0..r1_calldata.len() {
        trailing.append(*r1_calldata.at(i));
    }
    trailing.append(0xdead);
    assert_eq!(dispatcher.verify_round(trailing.span()), Result::Err('Trailing calldata'));
}

#[test]
#[should_panic(expected: ('point not on curve',))]
fn reject_noncanonical_signature_coordinate() {
    let dispatcher = deploy_verifier();
    let r1_file = FileTrait::new("tests/round1_calldata.txt");
    let r1_calldata = read_txt(@r1_file);

    // Shift signature.x (limbs at indices 1..5) by +BLS12_381.p (< 2^384).
    let [p0, p1, p2, p3] = BLS12_381.modulus;
    let p0_f: felt252 = p0.into();
    let p1_f: felt252 = p1.into();
    let p2_f: felt252 = p2.into();
    let p3_f: felt252 = p3.into();
    let x0: u128 = (*r1_calldata.at(1)).try_into().unwrap() + p0_f.try_into().unwrap();
    let c0: u128 = x0 / 0x1000000000000000000000000;
    let l0: u128 = x0 % 0x1000000000000000000000000;
    let x1: u128 = (*r1_calldata.at(2)).try_into().unwrap() + p1_f.try_into().unwrap() + c0;
    let c1: u128 = x1 / 0x1000000000000000000000000;
    let l1: u128 = x1 % 0x1000000000000000000000000;
    let x2: u128 = (*r1_calldata.at(3)).try_into().unwrap() + p2_f.try_into().unwrap() + c1;
    let c2: u128 = x2 / 0x1000000000000000000000000;
    let l2: u128 = x2 % 0x1000000000000000000000000;
    let l3: u128 = (*r1_calldata.at(4)).try_into().unwrap() + p3_f.try_into().unwrap() + c2;

    let mut bad = array![*r1_calldata.at(0), l0.into(), l1.into(), l2.into(), l3.into()];
    for i in 5..r1_calldata.len() {
        bad.append(*r1_calldata.at(i));
    }
    let _ = dispatcher.verify_round(bad.span());
}

#[test]
#[should_panic(expected: ('bls12-381 pt not in subgroup',))]
fn reject_out_of_subgroup_torsion_signature() {
    let dispatcher = deploy_verifier();
    let r1_file = FileTrait::new("tests/round1_calldata.txt");
    let r1_calldata = read_txt(@r1_file);

    // Substitute sig1 + T3 where T3 = (0, 2) is an order-3 cofactor torsion point on BLS12-381 G1.
    let mut bad = array![
        *r1_calldata.at(0), 0x8ab300a7601746263cf62e68, 0x3dc2102f8a33224e57ab9d15,
        0xe3f8baa9b4ad2a5dfa23f1cf, 0xcedaadb2e90078ab06cdef0, 0x903ce6c89e2af58772308755,
        0xa2c3ef90c4cfddf354cb7f0c, 0xf1e3714572ee015add790158, 0x17e85347655bc6a026b60f9f,
    ];
    for i in 9..r1_calldata.len() {
        bad.append(*r1_calldata.at(i));
    }
    let _ = dispatcher.verify_round(bad.span());
}

#[test]
#[should_panic(expected: ('m2c y1 not canonical',))]
fn reject_map_to_curve_parity_flip_neg_sig_forgery() {
    let dispatcher = deploy_verifier();
    // Full 2100-felt forgery for Quicknet round 2: canonical prime-subgroup -S paired with
    // _y1_hint + p parity-flipped -H(m).
    let forged_file = FileTrait::new("tests/round2_forged_neg_sig.txt");
    let forged_calldata = read_txt(@forged_file);
    let _ = dispatcher.verify_round(forged_calldata.span());
}
