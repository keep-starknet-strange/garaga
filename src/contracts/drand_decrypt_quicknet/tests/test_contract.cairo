use drand_decrypt_quicknet::drand_decrypt::{
    IDrandDecryptQuicknetDispatcher, IDrandDecryptQuicknetDispatcherTrait,
};
use drand_decrypt_quicknet::drand_decrypt_constants::VERIFIER_CLASS_HASH;
use snforge_std::fs::{FileTrait, read_txt};
use snforge_std::{ContractClassTrait, DeclareResultTrait, declare};

fn setup_decrypt() -> IDrandDecryptQuicknetDispatcher {
    let verifier = declare("DrandQuicknet").unwrap().contract_class();
    let verifier_hash: felt252 = (*verifier.class_hash).into();
    assert_eq!(verifier_hash, VERIFIER_CLASS_HASH);

    let contract = declare("DrandDecryptQuicknet").unwrap().contract_class();
    let (contract_address, _) = contract.deploy(@array![]).unwrap();
    IDrandDecryptQuicknetDispatcher { contract_address }
}

#[test]
fn test_decrypt_cipher_text_with_unverified_and_cached_round() {
    let dispatcher = setup_decrypt();
    let enc_file = FileTrait::new("tests/enc_round1_calldata.txt");
    let enc_cd = read_txt(@enc_file);
    let r1_file = FileTrait::new("tests/round1_calldata.txt");
    let r1_cd = read_txt(@r1_file);

    let mut full = array![];
    for x in enc_cd.span() {
        full.append(*x);
    }
    for x in r1_cd.span() {
        full.append(*x);
    }

    let expected: Array<u8> = array![
        0x68, 0x65, 0x6c, 0x6c, 0x6f, 0x5f, 0x67, 0x61, 0x72, 0x61, 0x67, 0x61, 0x5f, 0x31, 0x32,
        0x33,
    ];
    let msg1 = dispatcher.decrypt_cipher_text(full.span()).unwrap();
    assert_eq!(msg1, expected.span());

    // Cached round decryption needs only the DrandDecryptHint (no trailing DrandHint).
    let msg2 = dispatcher.decrypt_cipher_text(enc_cd.span()).unwrap();
    assert_eq!(msg2, expected.span());
}

#[test]
fn reject_decrypt_mismatched_round_proof_without_committing_other_round() {
    let dispatcher = setup_decrypt();
    let enc_file = FileTrait::new("tests/enc_round1_calldata.txt");
    let enc_cd = read_txt(@enc_file);
    let r1_file = FileTrait::new("tests/round1_calldata.txt");
    let r1_cd = read_txt(@r1_file);

    // Request round 2 decryption while attaching a valid proof for round 1.
    let mut mismatched = array![2];
    for i in 1..enc_cd.len() {
        mismatched.append(*enc_cd.at(i));
    }
    for x in r1_cd.span() {
        mismatched.append(*x);
    }

    assert_eq!(dispatcher.decrypt_cipher_text(mismatched.span()), Result::Err('Round mismatch'));
    // Round 1 must NOT have been silently committed into storage during the rejected call.
    assert_eq!(dispatcher.get_signature_for_round(1), Result::Err('Round not verified yet'));
}
