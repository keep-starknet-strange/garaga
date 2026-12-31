import assert from "node:assert/strict";
import { before, describe, test } from "node:test";
import { CURVES, CurveId } from "../../src/node/definitions.js";
import * as garaga from "../../src/node/index.js";

const scalar =
  0x123456789abcdef123456789abcdef123456789abcdef123456789abcdef1234n;
const signBit = 1n << 128n;
const limbMask = (1n << 96n) - 1n;
const glvCases = [
  {
    curveId: CurveId.BN254,
    order: 0x30644e72e131a029b85045b68181585d2833e84879b9709143e1f593f0000001n,
    eigenvalue: 0xb3c4d79d41a917585bfc41088d8daaa78b17ea66b99c90ddn,
    hintLength: 12,
  },
  {
    curveId: CurveId.BLS12_381,
    order: CURVES[CurveId.BLS12_381].n,
    eigenvalue: 0xac45a4010001a40200000000ffffffffn,
    hintLength: 28,
  },
  {
    curveId: CurveId.SECP256K1,
    order: CURVES[CurveId.SECP256K1].n,
    eigenvalue:
      0x5363ad4cc05c30e0a5261c028812645a122e22ea20816678df02967c1b23bd72n,
    hintLength: 12,
  },
];

function generator(curveId: CurveId): garaga.G1Point {
  const curve = CURVES[curveId];
  return curveId === CurveId.ED25519
    ? garaga.toWeirstrass(curve.Gx, curve.Gy)
    : [curve.Gx, curve.Gy];
}

function pointFromHint(hint: bigint[]): garaga.G1Point {
  const coordinate = (offset: number): bigint =>
    hint
      .slice(offset, offset + 4)
      .reduce((value, limb, index) => value + (limb << BigInt(96 * index)), 0n);
  return [coordinate(0), coordinate(4)];
}

describe("MSM GLV and cofactor hint soundness", () => {
  before(async () => {
    await garaga.init();
  });

  for (const { curveId, order, eigenvalue, hintLength } of glvCases) {
    test(`bounds the GLV reconstruction for curve ${curveId}`, () => {
      const hint = garaga.msmCalldataBuilder(
        [generator(curveId)],
        [scalar],
        curveId,
        { includePointsAndScalars: false },
      );
      assert.equal(hint.length, hintLength);
      const coefficients = hint.slice(8, 12).map((encoded) => {
        assert.ok(encoded >> 128n <= 1n);
        const magnitude = encoded % signBit;
        assert.ok(magnitude < 1n << 65n);
        return encoded >= signBit ? -magnitude : magnitude;
      }) as [bigint, bigint, bigint, bigint];
      const [u1, u2, v1, v2] = coefficients;
      const denominator = (((v1 + eigenvalue * v2) % order) + order) % order;
      assert.notEqual(denominator, 0n);
      assert.equal(
        (((u1 + eigenvalue * u2 + scalar * denominator) % order) + order) %
          order,
        0n,
      );
    });
  }

  for (const { curveId, hintLength } of [
    { curveId: CurveId.BLS12_381, hintLength: 28 },
    { curveId: CurveId.ED25519, hintLength: 18 },
  ]) {
    test(`retains cofactor records at scalar edges for curve ${curveId}`, () => {
      const curve = CURVES[curveId];
      const point = generator(curveId);
      for (const value of [0n, 1n, curve.n - 1n]) {
        const hint = garaga.msmCalldataBuilder([point], [value], curveId, {
          includePointsAndScalars: false,
        });
        assert.equal(hint.length, hintLength);
        assert.equal(
          hint.slice(0, 8).every((limb) => limb >= 0n && limb <= limbMask),
          true,
        );
        const expected: garaga.G1Point =
          value === 0n
            ? [0n, 0n]
            : value === 1n
              ? point
              : [point[0], curve.p - point[1]];
        assert.deepEqual(pointFromHint(hint), expected);
      }
    });
  }

  for (const value of [0n, 1n, 2n]) {
    test(`rejects BLS torsion inputs for scalar ${value}`, () => {
      assert.throws(
        () =>
          garaga.msmCalldataBuilder([[0n, 2n]], [value], CurveId.BLS12_381),
        /prime-order subgroup/,
      );
    });
  }

  for (const curveId of [
    CurveId.BN254,
    CurveId.BLS12_381,
    CurveId.SECP256K1,
    CurveId.SECP256R1,
    CurveId.ED25519,
  ]) {
    test(`rejects noncanonical coordinates for curve ${curveId}`, () => {
      const point = generator(curveId);
      assert.throws(
        () =>
          garaga.msmCalldataBuilder(
            [[point[0], point[1] + CURVES[curveId].p]],
            [2n],
            curveId,
          ),
        /canonical/,
      );
    });
  }

  for (const { curveId, order } of glvCases) {
    test(`rejects the unreduced scalar for curve ${curveId}`, () => {
      assert.throws(
        () =>
          garaga.msmCalldataBuilder([generator(curveId)], [order], curveId),
        /less than the curve order/,
      );
    });
  }
});
