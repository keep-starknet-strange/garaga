use core::circuit::{
    CircuitElement as CE, CircuitInput as CI, CircuitInputs, CircuitModulus, circuit_add,
    circuit_inverse, circuit_mul, circuit_sub, u384,
};
use core::num::traits::Zero;
use core::option::Option;
use garaga::basic_field_ops::neg_mod_p;
use garaga::circuits::ec;
use garaga::core::circuit::{AddInputResultTrait2, CircuitOutputsTrait, EvalCircuitTrait};
use garaga::definitions::{G2Point, G2PointZero, get_a, get_b_twist, get_modulus, get_p};
use garaga::utils::u384_lt;


#[generate_trait]
pub impl G2PointImpl of G2PointTrait {
    fn assert_on_curve_excluding_infinity(self: @G2Point, curve_index: usize) {
        if !self.is_on_curve_excluding_infinity(curve_index) {
            core::panic_with_felt252('point not on curve');
        }
    }
    fn is_on_curve_excluding_infinity(self: @G2Point, curve_index: usize) -> bool {
        let p = get_p(curve_index);
        if !u384_lt(*self.x0, p)
            || !u384_lt(*self.x1, p)
            || !u384_lt(*self.y0, p)
            || !u384_lt(*self.y1, p) {
            return false;
        }
        let (b20, b21) = get_b_twist(curve_index);
        let (check0, check1) = ec::run_IS_ON_CURVE_G2_circuit(
            *self, get_a(curve_index), b20, b21, curve_index,
        );
        return check0.is_zero() && check1.is_zero();
    }
    fn is_infinity(self: @G2Point) -> bool {
        return self.is_zero();
    }
    fn negate(self: @G2Point, curve_index: usize) -> G2Point {
        let modulus = get_modulus(curve_index);
        G2Point {
            x0: *self.x0,
            x1: *self.x1,
            y0: neg_mod_p(*self.y0, modulus),
            y1: neg_mod_p(*self.y1, modulus),
        }
    }
    fn assert_in_subgroup_excluding_infinity(self: @G2Point, curve_index: usize) {
        self.assert_on_curve_excluding_infinity(curve_index);
        match curve_index {
            0 => {
                // Scott 2021 (ePrint 2021/1130, Section 4.1) / gnark BN254 G2 subgroup check:
                // [x + 1]Q + psi([x]Q) + psi^2([x]Q) == [2]psi^3([x]Q), where x =
                // 0x44e992b44a6909f1.
                // Norm((x + 1) + x*psi + x*psi^2 - 2*x*psi^3) is divisible by r and coprime to h2 =
                // 2p - r.
                let modulus = get_modulus(0);
                let x_q = scalar_mul_by_bn254_seed(*self);
                let (psi_x_q, psi2_x_q, psi3_x_q) = psi_123_bn254(x_q, modulus);
                let lhs = ec_safe_add_g2_canonical(
                    ec_safe_add_g2_canonical(
                        ec_safe_add_g2_canonical(x_q, *self, modulus), psi_x_q, modulus,
                    ),
                    psi2_x_q,
                    modulus,
                );
                let (rhs) = ec::run_DOUBLE_EC_POINT_G2_A_EQ_0_circuit(psi3_x_q, modulus);
                if lhs != rhs {
                    core::panic_with_felt252('bn254 g2 pt not in subgroup');
                }
            },
            1 => {
                let modulus = get_modulus(curve_index);
                let (psi_Q) = ec::run_PSI_G2_BLS12_381_circuit(*self, modulus);
                let seed_Q = scalar_mul_by_bls12_381_seed(*self);
                if psi_Q != seed_Q {
                    core::panic_with_felt252('bls12-381 pt not in subgroup');
                }
            },
            _ => { core::panic_with_felt252('invalid curve index') },
        }
    }
}

/// G2 Ops for BLS12-381.

/// Adds two elliptic curve points on a given curve twist.
///
/// # Assumptions
/// - The curve equation is of the form y^2 = x^3 + b [Fp2] (i.e. a = 0) for the given curve index.
/// - The curve index should be either 0 (BN254) or 1 (BLS12_381). Behavior is undefined otherwise.
/// - The points are on the curve (can be the point at infinity as well).
///
/// # Returns
/// - Point at infinity if the points have the same x coordinate and opposite y coordinates.
/// - The result of the addition otherwise.
pub fn ec_safe_add_g2(p: G2Point, q: G2Point, curve_index: usize) -> G2Point {
    if p.is_infinity() {
        return q;
    }
    if q.is_infinity() {
        return p;
    }
    let modulus = get_modulus(curve_index);
    let same_x = eq_mod_p(p.x0, p.x1, q.x0, q.x1, modulus);

    if same_x {
        let opposite_y = eq_neg_mod_p(p.y0, p.y1, q.y0, q.y1, modulus);

        if opposite_y {
            return G2PointZero::zero(); // Point at infinity
        } else {
            let (res) = ec::run_DOUBLE_EC_POINT_G2_A_EQ_0_circuit(p, modulus);
            return res;
        }
    } else {
        let (res) = ec::run_ADD_EC_POINTS_G2_circuit(p, q, modulus);
        return res;
    }
}

#[inline(never)]
pub fn ec_safe_add_g2_canonical(p: G2Point, q: G2Point, modulus: CircuitModulus) -> G2Point {
    if p.is_infinity() {
        return q;
    }
    if q.is_infinity() {
        return p;
    }
    if p.x0 == q.x0 && p.x1 == q.x1 {
        if p.y0 == q.y0 && p.y1 == q.y1 && !(p.y0.is_zero() && p.y1.is_zero()) {
            let (res) = ec::run_DOUBLE_EC_POINT_G2_A_EQ_0_circuit(p, modulus);
            return res;
        }
        return G2PointZero::zero();
    }
    let (res) = ec::run_ADD_EC_POINTS_G2_circuit(p, q, modulus);
    res
}

/// Multiplies a G2 point by a u256 scalar.
///
/// # Returns
/// - `Option::None` if the point is not on the curve.
///
/// # Notes
/// - `curve_index` should be either 0 (BN254) or 1 (BLS12_381). Behavior is undefined otherwise.
/// - Input points outside of the r-torsion subgroup are supported.
pub fn ec_mul(pt: G2Point, s: u256, curve_index: usize) -> Option<G2Point> {
    if pt.is_zero() {
        // Input point is at infinity, return it
        return Option::Some(pt);
    } else if pt.is_on_curve_excluding_infinity(curve_index) {
        if s == 0 {
            return Option::Some(G2PointZero::zero());
        } else if s == 1 {
            return Option::Some(pt);
        } else {
            // Point is on the curve.
            // s is >= 2.
            let bits = get_bits_little(s);
            let pt = ec_mul_inner(pt, bits, curve_index);
            return Option::Some(pt);
        }
    } else {
        // Point is not on the curve
        return Option::None;
    }
}

// Returns the bits of a 256 bit number in little endian format.
pub fn get_bits_little(s: u256) -> Array<felt252> {
    let mut bits = ArrayTrait::new();
    let mut s_low = s.low;
    while s_low != 0 {
        let (q, r) = core::traits::DivRem::div_rem(s_low, 2);
        bits.append(r.into());
        s_low = q;
    }
    let mut s_high = s.high;
    if s_high != 0 {
        while bits.len() != 128 {
            bits.append(0);
        }
    }
    while s_high != 0 {
        let (q, r) = core::traits::DivRem::div_rem(s_high, 2);
        bits.append(r.into());
        s_high = q;
    }
    bits
}


// Should not be called outside of ec_mul.
// The size of bits array must be at minimum 2 and the point must be canonical and strictly on the
// curve.
fn ec_mul_inner(pt: G2Point, mut bits: Array<felt252>, curve_index: usize) -> G2Point {
    let mut temp = pt; // 2^0 * pt
    let mut result: G2Point = G2PointZero::zero();
    let modulus = get_modulus(curve_index);

    for bit in bits {
        if bit != 0 {
            result = ec_safe_add_g2_canonical(temp, result, modulus);
        }
        if temp.y0.is_zero() && temp.y1.is_zero() {
            // P = -P. Doubling will result in a point at infinity.
            temp = G2PointZero::zero();
        } else {
            let (_temp) = ec::run_DOUBLE_EC_POINT_G2_A_EQ_0_circuit(temp, modulus);
            temp = _temp; // 2^i * pt
        }
    }

    return result;
}

// returns true if a == b mod p bls12-381
#[inline]
pub fn eq_mod_p(a0: u384, a1: u384, b0: u384, b1: u384, modulus: CircuitModulus) -> bool {
    let _a0 = CE::<CI<0>> {};
    let _a1 = CE::<CI<1>> {};
    let _b0 = CE::<CI<2>> {};
    let _b1 = CE::<CI<3>> {};
    let sub0 = circuit_sub(_a0, _b0);
    let sub1 = circuit_sub(_a1, _b1);

    let outputs = (sub0, sub1)
        .new_inputs()
        .next_2(a0)
        .next_2(a1)
        .next_2(b0)
        .next_2(b1)
        .done_2()
        .eval(modulus)
        .unwrap();

    return outputs.get_output(sub0).is_zero() && outputs.get_output(sub1).is_zero();
}

// returns true if a == -b mod p bls12-381
#[inline]
pub fn eq_neg_mod_p(a0: u384, a1: u384, b0: u384, b1: u384, modulus: CircuitModulus) -> bool {
    let _a0 = CE::<CI<0>> {};
    let _a1 = CE::<CI<1>> {};
    let _b0 = CE::<CI<2>> {};
    let _b1 = CE::<CI<3>> {};
    let check0 = circuit_add(_a0, _b0);
    let check1 = circuit_add(_a1, _b1);

    let outputs = (check0, check1)
        .new_inputs()
        .next_2(a0)
        .next_2(a1)
        .next_2(b0)
        .next_2(b1)
        .done_2()
        .eval(modulus)
        .unwrap();

    return outputs.get_output(check0).is_zero() && outputs.get_output(check1).is_zero();
}


// Computes [x]Q where x is the BLS12-381 seed parameter.
//
// # Assumptions
// - Q lies on the BLS12-381 G2 twist curve
// - Q is not the point at infinity
//
// # Completeness
// During the fixed addition chain an intermediate point may become
// P = (x, 0). Such a point is a 2-torsion element (order 2) and doubling it
// yields the point at infinity, causing the doubling circuit to fail.
//
// The BLS12-381 G2 twist contains exactly three finite 2-torsion points
// (all with y = (0,0)) plus the point at infinity.
//
// • If the input Q is already in the prime-order subgroup r,
//   no 2-torsion point can ever be reached; the probability is exactly 0.
// • For a uniformly random point of E(Fₚ²) the probability of hitting such an
//   intermediate is 3 / |E(Fₚ²)| ≈ 2⁻⁷⁶¹, which is cryptographically
//   negligible.
//
// Hence the routine is complete for all subgroup inputs and may only fail on
// an astronomically small fraction of out-of-subgroup points.
// This is acceptable because the function is invoked precisely for subgroup testing.
pub fn scalar_mul_by_bls12_381_seed(q: G2Point) -> G2Point {
    let modulus = get_modulus(1);
    // Triple.
    let (z) = ec::run_DOUBLE_EC_POINT_G2_A_EQ_0_circuit(q, modulus);
    let (z) = ec::run_ADD_EC_POINTS_G2_circuit(z, q, modulus);
    // Double.
    let (z) = ec::run_DOUBLE_EC_POINT_G2_A_EQ_0_circuit(z, modulus);
    // Double and add.
    let (z) = ec::run_DOUBLE_AND_ADD_EC_POINTS_G2_circuit(z, q, modulus);
    // Double 2 times.
    let (z) = double_n_times(z, 2, modulus);
    // Double and add.
    let (z) = ec::run_DOUBLE_AND_ADD_EC_POINTS_G2_circuit(z, q, modulus);
    // Double 8 times.
    let (z) = double_n_times(z, 8, modulus);
    // Double and add.
    let (z) = ec::run_DOUBLE_AND_ADD_EC_POINTS_G2_circuit(z, q, modulus);
    // Double 31 times.
    let (z) = double_n_times(z, 31, modulus);
    // Double and add.
    let (z) = ec::run_DOUBLE_AND_ADD_EC_POINTS_G2_circuit(z, q, modulus);
    // Double 16 times.
    let (z) = double_n_times(z, 16, modulus);
    return z.negate(1); // Negative seed parameter.
}

const BN254_X_SEED_2BIT_OPS: [u8; 34] = [
    3, 1, 1, 0, 2, 1, 1, 2, 0, 1, 1, 2, 2, 2, 1, 3, 1, 0, 1, 1, 1, 2, 1, 0, 1, 0, 3, 1, 1, 0, 3, 2,
    3, 1,
];

// Computes [x]Q where x = 0x44e992b44a6909f1 is the BN254 seed parameter.
// Since #E'(Fp2) = r * (2p - r) is odd and coprime to x, no non-infinity point on E'(Fp2)
// ever hits 2-torsion during doubling.
#[inline(never)]
pub fn scalar_mul_by_bn254_seed(q: G2Point) -> G2Point {
    let modulus = get_modulus(0);
    let neg_q = q.negate(0);
    let mut z = q;
    let mut ops = BN254_X_SEED_2BIT_OPS.span();
    while let Option::Some(op) = ops.pop_front() {
        z = match *op {
            0 => {
                let (res) = ec::run_DOUBLE_EC_POINT_G2_A_EQ_0_circuit(z, modulus);
                res
            },
            3 => quadruple_g2_a_eq_0(z, modulus),
            _ => {
                let addend = if *op == 1 {
                    q
                } else {
                    neg_q
                };
                quadruple_and_add_g2_a_eq_0(z, addend, modulus)
            },
        };
    }
    z
}

// Computes (psi(P), psi^2(P), psi^3(P)) on BN254 G2 twist y^2 = x^3 + 3 / (9 + i).
#[inline(never)]
fn psi_123_bn254(p: G2Point, modulus: CircuitModulus) -> (G2Point, G2Point, G2Point) {
    let c0 = CE::<CI<0>> {};
    let nr1p2_0 = CE::<CI<1>> {};
    let nr1p2_1 = CE::<CI<2>> {};
    let nr1p3_0 = CE::<CI<3>> {};
    let nr1p3_1 = CE::<CI<4>> {};
    let nr2p2 = CE::<CI<5>> {};

    let x0 = CE::<CI<6>> {};
    let x1 = CE::<CI<7>> {};
    let y0 = CE::<CI<8>> {};
    let y1 = CE::<CI<9>> {};

    // psi(P): (conj(x) * nr1p2, conj(y) * nr1p3)
    // (a0 - i*a1)(b0 + i*b1) = (a0*b0 + a1*b1) + i*(a0*b1 - a1*b0)
    let p1_x0 = circuit_add(circuit_mul(x0, nr1p2_0), circuit_mul(x1, nr1p2_1));
    let p1_x1 = circuit_sub(circuit_mul(x0, nr1p2_1), circuit_mul(x1, nr1p2_0));
    let p1_y0 = circuit_add(circuit_mul(y0, nr1p3_0), circuit_mul(y1, nr1p3_1));
    let p1_y1 = circuit_sub(circuit_mul(y0, nr1p3_1), circuit_mul(y1, nr1p3_0));

    // psi^2(P): (nr2p2 * x0, nr2p2 * x1, -y0, -y1)
    let p2_x0 = circuit_mul(x0, nr2p2);
    let p2_x1 = circuit_mul(x1, nr2p2);
    let p2_y0 = circuit_sub(c0, y0);
    let p2_y1 = circuit_sub(c0, y1);

    // psi^3(P) = psi^2(psi(P)): (nr2p2 * p1_x0, nr2p2 * p1_x1, -p1_y0, -p1_y1)
    let p3_x0 = circuit_mul(p1_x0, nr2p2);
    let p3_x1 = circuit_mul(p1_x1, nr2p2);
    let p3_y0 = circuit_sub(c0, p1_y0);
    let p3_y1 = circuit_sub(c0, p1_y1);

    let outputs = (
        p1_x0, p1_x1, p1_y0, p1_y1, p2_x0, p2_x1, p2_y0, p2_y1, p3_x0, p3_x1, p3_y0, p3_y1,
    )
        .new_inputs()
        .next_2([0x0, 0x0, 0x0, 0x0])
        .next_2([0xc2c3330c99e39557176f553d, 0x4c0bec3cf559b143b78cc310, 0x2fb347984f7911f7, 0x0])
        .next_2([0xb7c9dce1665d51c640fcba2, 0x4ba4cc8bd75a079432ae2a1d, 0x16c9e55061ebae20, 0x0])
        .next_2([0xa9c95998dc54014671a0135a, 0xdc5ec698b6e2f9b9dbaae0ed, 0x63cf305489af5dc, 0x0])
        .next_2([0x8fa25bd282d37f632623b0e3, 0x704b5a7ec796f2b21807dc9, 0x7c03cbcac41049a, 0x0])
        .next_2([0xbb966e3de4bd44e5607cfd48, 0x5e6dd9e7e0acccb0c28f069f, 0x30644e72e131a029, 0x0])
        .next_2(p.x0)
        .next_2(p.x1)
        .next_2(p.y0)
        .next_2(p.y1)
        .done_2()
        .eval(modulus)
        .unwrap();

    (
        G2Point {
            x0: outputs.get_output(p1_x0),
            x1: outputs.get_output(p1_x1),
            y0: outputs.get_output(p1_y0),
            y1: outputs.get_output(p1_y1),
        },
        G2Point {
            x0: outputs.get_output(p2_x0),
            x1: outputs.get_output(p2_x1),
            y0: outputs.get_output(p2_y0),
            y1: outputs.get_output(p2_y1),
        },
        G2Point {
            x0: outputs.get_output(p3_x0),
            x1: outputs.get_output(p3_x1),
            y0: outputs.get_output(p3_y0),
            y1: outputs.get_output(p3_y1),
        },
    )
}

#[inline(never)]
fn quadruple_g2_a_eq_0(p: G2Point, modulus: CircuitModulus) -> G2Point {
    let c3 = CE::<CI<0>> {};
    let c0 = CE::<CI<1>> {};
    let (x0_0, x1_0, y0_0, y1_0) = (CE::<CI<2>> {}, CE::<CI<3>> {}, CE::<CI<4>> {}, CE::<CI<5>> {});

    // Step 1: 2 * P
    let s2_0 = circuit_mul(circuit_add(x0_0, x1_0), circuit_sub(x0_0, x1_0));
    let s3_0 = circuit_mul(x0_0, x1_0);
    let num0_0 = circuit_mul(s2_0, c3);
    let num1_0 = circuit_mul(circuit_add(s3_0, s3_0), c3);
    let den0_0 = circuit_add(y0_0, y0_0);
    let den1_0 = circuit_add(y1_0, y1_0);
    let inv_n_0 = circuit_inverse(
        circuit_add(circuit_mul(den0_0, den0_0), circuit_mul(den1_0, den1_0)),
    );
    let inv0_0 = circuit_mul(den0_0, inv_n_0);
    let inv1_0 = circuit_sub(c0, circuit_mul(den1_0, inv_n_0));
    let lam0_0 = circuit_sub(circuit_mul(num0_0, inv0_0), circuit_mul(num1_0, inv1_0));
    let lam1_0 = circuit_add(circuit_mul(num0_0, inv1_0), circuit_mul(num1_0, inv0_0));
    let lsq0_0 = circuit_mul(circuit_add(lam0_0, lam1_0), circuit_sub(lam0_0, lam1_0));
    let lm_0 = circuit_mul(lam0_0, lam1_0);
    let lsq1_0 = circuit_add(lm_0, lm_0);
    let x0_1 = circuit_sub(circuit_sub(lsq0_0, x0_0), x0_0);
    let x1_1 = circuit_sub(circuit_sub(lsq1_0, x1_0), x1_0);
    let dx0_0 = circuit_sub(x0_0, x0_1);
    let dx1_0 = circuit_sub(x1_0, x1_1);
    let y0_1 = circuit_sub(
        circuit_sub(circuit_mul(lam0_0, dx0_0), circuit_mul(lam1_0, dx1_0)), y0_0,
    );
    let y1_1 = circuit_sub(
        circuit_add(circuit_mul(lam0_0, dx1_0), circuit_mul(lam1_0, dx0_0)), y1_0,
    );

    // Step 2: 4 * P
    let s2_1 = circuit_mul(circuit_add(x0_1, x1_1), circuit_sub(x0_1, x1_1));
    let s3_1 = circuit_mul(x0_1, x1_1);
    let num0_1 = circuit_mul(s2_1, c3);
    let num1_1 = circuit_mul(circuit_add(s3_1, s3_1), c3);
    let den0_1 = circuit_add(y0_1, y0_1);
    let den1_1 = circuit_add(y1_1, y1_1);
    let inv_n_1 = circuit_inverse(
        circuit_add(circuit_mul(den0_1, den0_1), circuit_mul(den1_1, den1_1)),
    );
    let inv0_1 = circuit_mul(den0_1, inv_n_1);
    let inv1_1 = circuit_sub(c0, circuit_mul(den1_1, inv_n_1));
    let lam0_1 = circuit_sub(circuit_mul(num0_1, inv0_1), circuit_mul(num1_1, inv1_1));
    let lam1_1 = circuit_add(circuit_mul(num0_1, inv1_1), circuit_mul(num1_1, inv0_1));
    let lsq0_1 = circuit_mul(circuit_add(lam0_1, lam1_1), circuit_sub(lam0_1, lam1_1));
    let lm_1 = circuit_mul(lam0_1, lam1_1);
    let lsq1_1 = circuit_add(lm_1, lm_1);
    let x0_2 = circuit_sub(circuit_sub(lsq0_1, x0_1), x0_1);
    let x1_2 = circuit_sub(circuit_sub(lsq1_1, x1_1), x1_1);
    let dx0_1 = circuit_sub(x0_1, x0_2);
    let dx1_1 = circuit_sub(x1_1, x1_2);
    let y0_2 = circuit_sub(
        circuit_sub(circuit_mul(lam0_1, dx0_1), circuit_mul(lam1_1, dx1_1)), y0_1,
    );
    let y1_2 = circuit_sub(
        circuit_add(circuit_mul(lam0_1, dx1_1), circuit_mul(lam1_1, dx0_1)), y1_1,
    );

    let outputs = (x0_2, x1_2, y0_2, y1_2)
        .new_inputs()
        .next_2([0x3, 0x0, 0x0, 0x0])
        .next_2([0x0, 0x0, 0x0, 0x0])
        .next_2(p.x0)
        .next_2(p.x1)
        .next_2(p.y0)
        .next_2(p.y1)
        .done_2()
        .eval(modulus)
        .unwrap();

    G2Point {
        x0: outputs.get_output(x0_2),
        x1: outputs.get_output(x1_2),
        y0: outputs.get_output(y0_2),
        y1: outputs.get_output(y1_2),
    }
}

#[inline(never)]
fn double_4_g2_a_eq_0(p: G2Point, modulus: CircuitModulus) -> G2Point {
    let p4 = quadruple_g2_a_eq_0(p, modulus);
    quadruple_g2_a_eq_0(p4, modulus)
}

// Computes [4]p + q = [2]([2]p) + q in a single circuit.
#[inline(never)]
fn quadruple_and_add_g2_a_eq_0(p: G2Point, q: G2Point, modulus: CircuitModulus) -> G2Point {
    let c3 = CE::<CI<0>> {};
    let c0 = CE::<CI<1>> {};
    let (x0_0, x1_0, y0_0, y1_0) = (CE::<CI<2>> {}, CE::<CI<3>> {}, CE::<CI<4>> {}, CE::<CI<5>> {});
    let (qx0, qx1, qy0, qy1) = (CE::<CI<6>> {}, CE::<CI<7>> {}, CE::<CI<8>> {}, CE::<CI<9>> {});

    // Step 1: P1 = 2 * P
    let s2_0 = circuit_mul(circuit_add(x0_0, x1_0), circuit_sub(x0_0, x1_0));
    let s3_0 = circuit_mul(x0_0, x1_0);
    let num0_0 = circuit_mul(s2_0, c3);
    let num1_0 = circuit_mul(circuit_add(s3_0, s3_0), c3);
    let den0_0 = circuit_add(y0_0, y0_0);
    let den1_0 = circuit_add(y1_0, y1_0);
    let inv_n_0 = circuit_inverse(
        circuit_add(circuit_mul(den0_0, den0_0), circuit_mul(den1_0, den1_0)),
    );
    let inv0_0 = circuit_mul(den0_0, inv_n_0);
    let inv1_0 = circuit_sub(c0, circuit_mul(den1_0, inv_n_0));
    let lam0_0 = circuit_sub(circuit_mul(num0_0, inv0_0), circuit_mul(num1_0, inv1_0));
    let lam1_0 = circuit_add(circuit_mul(num0_0, inv1_0), circuit_mul(num1_0, inv0_0));
    let lsq0_0 = circuit_mul(circuit_add(lam0_0, lam1_0), circuit_sub(lam0_0, lam1_0));
    let lm_0 = circuit_mul(lam0_0, lam1_0);
    let lsq1_0 = circuit_add(lm_0, lm_0);
    let px0 = circuit_sub(circuit_sub(lsq0_0, x0_0), x0_0);
    let px1 = circuit_sub(circuit_sub(lsq1_0, x1_0), x1_0);
    let dx0_0 = circuit_sub(x0_0, px0);
    let dx1_0 = circuit_sub(x1_0, px1);
    let py0 = circuit_sub(
        circuit_sub(circuit_mul(lam0_0, dx0_0), circuit_mul(lam1_0, dx1_0)), y0_0,
    );
    let py1 = circuit_sub(
        circuit_add(circuit_mul(lam0_0, dx1_0), circuit_mul(lam1_0, dx0_0)), y1_0,
    );

    // Step 2: 2 * P1 + Q
    let t0 = circuit_sub(qy0, py0);
    let t1 = circuit_sub(qy1, py1);
    let t2 = circuit_sub(qx0, px0);
    let t3 = circuit_sub(qx1, px1);
    let t7 = circuit_inverse(circuit_add(circuit_mul(t2, t2), circuit_mul(t3, t3)));
    let t8 = circuit_mul(t2, t7);
    let t10 = circuit_sub(c0, circuit_mul(t3, t7));
    let t13 = circuit_sub(circuit_mul(t0, t8), circuit_mul(t1, t10));
    let t16 = circuit_add(circuit_mul(t0, t10), circuit_mul(t1, t8));
    let t19 = circuit_mul(circuit_add(t13, t16), circuit_sub(t13, t16));
    let t20 = circuit_mul(t13, t16);
    let t21 = circuit_add(t20, t20);
    let t24 = circuit_sub(t19, circuit_add(px0, qx0));
    let t25 = circuit_sub(t21, circuit_add(px1, qx1));
    let t26 = circuit_add(py0, py0);
    let t27 = circuit_add(py1, py1);
    let t28 = circuit_sub(t24, px0);
    let t29 = circuit_sub(t25, px1);
    let t33 = circuit_inverse(circuit_add(circuit_mul(t28, t28), circuit_mul(t29, t29)));
    let t34 = circuit_mul(t28, t33);
    let t36 = circuit_sub(c0, circuit_mul(t29, t33));
    let t39 = circuit_sub(circuit_mul(t26, t34), circuit_mul(t27, t36));
    let t42 = circuit_add(circuit_mul(t26, t36), circuit_mul(t27, t34));
    let t43 = circuit_add(t13, t39);
    let t44 = circuit_add(t16, t42);
    let t47 = circuit_mul(circuit_add(t43, t44), circuit_sub(t43, t44));
    let t48 = circuit_mul(t43, t44);
    let t49 = circuit_add(t48, t48);
    let rx0 = circuit_sub(t47, circuit_add(px0, t24));
    let rx1 = circuit_sub(t49, circuit_add(px1, t25));
    let t54 = circuit_sub(rx0, px0);
    let t55 = circuit_sub(rx1, px1);
    let t58 = circuit_sub(circuit_mul(t43, t54), circuit_mul(t44, t55));
    let t61 = circuit_add(circuit_mul(t43, t55), circuit_mul(t44, t54));
    let ry0 = circuit_sub(t58, py0);
    let ry1 = circuit_sub(t61, py1);

    let outputs = (rx0, rx1, ry0, ry1)
        .new_inputs()
        .next_2([0x3, 0x0, 0x0, 0x0])
        .next_2([0x0, 0x0, 0x0, 0x0])
        .next_2(p.x0)
        .next_2(p.x1)
        .next_2(p.y0)
        .next_2(p.y1)
        .next_2(q.x0)
        .next_2(q.x1)
        .next_2(q.y0)
        .next_2(q.y1)
        .done_2()
        .eval(modulus)
        .unwrap();

    G2Point {
        x0: outputs.get_output(rx0),
        x1: outputs.get_output(rx1),
        y0: outputs.get_output(ry0),
        y1: outputs.get_output(ry1),
    }
}

fn double_n_times(p: G2Point, mut n: usize, modulus: CircuitModulus) -> (G2Point,) {
    let mut res = p;
    while n >= 4 {
        res = double_4_g2_a_eq_0(res, modulus);
        n -= 4;
    }
    while n >= 2 {
        res = quadruple_g2_a_eq_0(res, modulus);
        n -= 2;
    }
    for _ in 0..n {
        let (tmp) = ec::run_DOUBLE_EC_POINT_G2_A_EQ_0_circuit(res, modulus);
        res = tmp;
    }
    return (res,);
}
#[cfg(test)]
mod tests {
    use garaga::definitions::BLS_G2_GENERATOR;
    use super::{G2Point, G2PointZero, ec_mul, u384};
    #[test]
    fn test_ec_mul_g2() {
        let g = BLS_G2_GENERATOR;

        let s = 0;
        let curve_index = 1;
        let r = ec_mul(g, s, curve_index).unwrap();
        assert!(r == G2PointZero::zero());

        let s: u256 = 1;
        let r = ec_mul(g, s, curve_index).unwrap();
        assert!(r == g);

        let s: u256 = 2;
        let g2: G2Point = G2Point {
            x0: u384 {
                limb0: 0xf3611b78c952aacab827a053,
                limb1: 0xe1ea1e1e4d00dbae81f14b0b,
                limb2: 0xcc7ed5863bc0b995b8825e0e,
                limb3: 0x1638533957d540a9d2370f17,
            },
            x1: u384 {
                limb0: 0xb57ec72a6178288c47c33577,
                limb1: 0x728114d1031e1572c6c886f6,
                limb2: 0x730a124fd70662a904ba1074,
                limb3: 0xa4edef9c1ed7f729f520e47,
            },
            y0: u384 {
                limb0: 0x764bf3bd999d95d71e4c9899,
                limb1: 0xbfe6bd221e47aa8ae88dece9,
                limb2: 0x2b5256789a66da69bf91009c,
                limb3: 0x468fb440d82b0630aeb8dca,
            },
            y1: u384 {
                limb0: 0xa59c8967acdefd8b6e36ccf3,
                limb1: 0x97003f7a13c308f5422e1aa0,
                limb2: 0x3f887136a43253d9c66c4116,
                limb3: 0xf6d4552fa65dd2638b36154,
            },
        };
        let r = ec_mul(g, s, curve_index).unwrap();
        assert!(r == g2);

        let s: u256 = 3;
        let g3: G2Point = G2Point {
            x0: u384 {
                limb0: 0x866f09d516020ef82324afae,
                limb1: 0xa0c75df1c04d6d7a50a030fc,
                limb2: 0xdccb23ae691ae54329781315,
                limb3: 0x122915c824a0857e2ee414a3,
            },
            x1: u384 {
                limb0: 0x937cc6d9d6a44aaa56ca66dc,
                limb1: 0x5062650f8d251c96eb480673,
                limb2: 0x7e0550ff2ac480905396eda5,
                limb3: 0x9380275bbc8e5dcea7dc4dd,
            },
            y0: u384 {
                limb0: 0x8b52fdf2455e44813ecfd892,
                limb1: 0x326ac738fef5c721479dfd94,
                limb2: 0xbc1a6f0136961d1e3b20b1a7,
                limb3: 0xb21da7955969e61010c7a1a,
            },
            y1: u384 {
                limb0: 0xb975b9edea56d53f23a0e849,
                limb1: 0x714150a166bfbd6bcf6b3b58,
                limb2: 0xa36cfe5f62a7e42e0bf1c1ed,
                limb3: 0x8f239ba329b3967fe48d718,
            },
        };
        let r = ec_mul(g, s, curve_index).unwrap();
        assert!(r == g3);

        let s = 0xffffffffffffffffffffffffffffffff;
        let g4: G2Point = G2Point {
            x0: u384 {
                limb0: 0xae40a8b5aee95e54aedee2e7,
                limb1: 0x6e0699501c5035eed8fc5162,
                limb2: 0xbee76829b76806d1b6617bf8,
                limb3: 0x5026c3305c1267922077393,
            },
            x1: u384 {
                limb0: 0x10c08c4b0a70e02491c3c435,
                limb1: 0x591ef738050b3ce067e2016f,
                limb2: 0xdd6e0a179e2ce3c1399c5273,
                limb3: 0xd5c9af9b97e94f90cb4aba3,
            },
            y0: u384 {
                limb0: 0x93be53660cebb92c90d4fa87,
                limb1: 0xfbf63ca94e1d0ffd65801863,
                limb2: 0xd24fd9a06d72f1dc57f15f0a,
                limb3: 0x100dbfd4f271378e85171313,
            },
            y1: u384 {
                limb0: 0xb7296e587409163eecd3ef5d,
                limb1: 0x8a065d6871fa185d15703e78,
                limb2: 0x8a85fb95bb90eb5c7a0d81a9,
                limb3: 0x157cf362e91a3c96640bd973,
            },
        };
        let r = ec_mul(g, s, curve_index).unwrap();
        assert!(r == g4);

        //
        let s = 0x100000000000000000000000000000001;
        let g5: G2Point = G2Point {
            x0: u384 {
                limb0: 0x2131be4b061714de5a11407d,
                limb1: 0xd41318f9bcade1fee985310b,
                limb2: 0xb2669e638a7b78b7ba5c6751,
                limb3: 0xa5284fb2911d4e2f445e714,
            },
            x1: u384 {
                limb0: 0x712edcaf95ed642a8237e6fd,
                limb1: 0xed6fccd7b64896ebb6ffb3d9,
                limb2: 0xfcb88d23294a46657b8d2482,
                limb3: 0x143ef485b660d37036fc18e2,
            },
            y0: u384 {
                limb0: 0xaa5b7ff57bdbf47e6ab49121,
                limb1: 0xc14cded56b4a44e022320616,
                limb2: 0xdd5105feb3fdc5b10edb5afa,
                limb3: 0x175d2c78538490ce02fcead8,
            },
            y1: u384 {
                limb0: 0x23893f1bb0fdb0533584b05f,
                limb1: 0x420d425d79dcd48b26d87814,
                limb2: 0xc932fa90468e6b9dfd658cc9,
                limb3: 0xe5fac70e9096e97adc6dd89,
            },
        };
        let r = ec_mul(g, s, curve_index).unwrap();
        assert!(r == g5);
    }
}
