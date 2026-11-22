import test from "node:test";
import assert from "node:assert/strict";
import { bech32Encode, bech32Decode, convertBits, evmToQor, qorToEvm, hexToBytes, isQorAddress } from "../src/lib/bech32.ts";

// BIP-173 reference vector: P2WPKH for hash160 751e76e8199196d454941c45d1b3a323f1433bd6
test("bech32 matches the BIP-173 segwit vector", () => {
  const program = hexToBytes("751e76e8199196d454941c45d1b3a323f1433bd6");
  const data = [0, ...convertBits(program, 8, 5, true)];
  assert.equal(bech32Encode("bc", data), "bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t4");
});

test("bech32Decode round-trips and verifies checksum", () => {
  const { hrp, data5 } = bech32Decode("bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t4");
  assert.equal(hrp, "bc");
  assert.equal(data5[0], 0);
  assert.throws(() => bech32Decode("bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t5"), /checksum/);
});

test("evmToQor / qorToEvm round-trip with the qor prefix", () => {
  const evm = "0x9858effd232b4033e47d90003d41ec34ecaeda94";
  const qor = evmToQor(evm);
  assert.ok(qor.startsWith("qor1"));
  assert.equal(qor.length, 42); // 3 (hrp) + 1 + 32 data chars + 6 checksum
  assert.equal(qorToEvm(qor), evm);
});

test("qorToEvm rejects other prefixes and bad input", () => {
  assert.throws(() => qorToEvm("bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t4"), /prefix/);
  assert.equal(isQorAddress("not-an-address"), false);
  assert.throws(() => evmToQor("0x1234"), /20 bytes/);
});
