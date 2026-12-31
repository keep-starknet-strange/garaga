pub mod algebra {
    pub mod extf_mul;
    pub mod g1g2pair;
    pub mod g1point;
    pub mod g2point;
    pub mod polynomial;
    pub mod rational_function;
}
pub mod calldata;
pub mod constants;

pub mod crypto {
    pub mod mmr {
        pub mod mmr_accumulator;
        pub mod mmr_membership_proof;
        pub mod mmr_successor_proof;
        pub mod mmr_trait;
        pub mod shared_advanced;
        pub mod shared_basic;
        pub const TOO_MANY_LEAFS_ERR: &str =
            "internal error: Merkle Mountain Ranges should have at most 2^63 leafs";
    }
    pub mod digest;
    pub mod merkle_tree;
    #[allow(dead_code)]
    pub mod poseidon_bn254;
    pub(crate) mod poseidon_stark252;
}
pub mod definitions;
pub mod ecip {
    pub mod core;
    pub mod ff;
}
pub mod frobenius;
pub mod io;

pub mod pairing {
    pub mod final_exp_witness;
    pub mod multi_miller_loop;
    pub mod multi_pairing_check;
}

pub mod poseidon_transcript;

pub mod hints {
    pub mod eisenstein;
    pub mod fake_glv;
    pub mod lattice;
}

// automatically excludes python bindings on wasm32-unknown-unknown (pyo3 not supported)
#[cfg(all(feature = "python", not(target_arch = "wasm32")))]
pub mod python_bindings;

// only include wasm bindings when both wasm feature is enabled AND on wasm32 target
#[cfg(all(feature = "wasm", target_arch = "wasm32"))]
pub mod wasm_bindings;
