// SPDX-License-Identifier: Apache-2.0
// ============================================================================
// CSE_top testbench -- drives the AES command port and checks:
//   * reset state
//   * AES-128: FIPS-197 App.C.1, NIST AESAVS all-zero KAT, SP800-38A F.1.1
//     and an all-ones vector; AES-192: FIPS-197 C.2, SP800-38A F.1.3;
//     AES-256: FIPS-197 C.3, SP800-38A F.1.5, AESAVS all-zero key and an
//     all-ones vector: encrypt matches the known ciphertext, decrypt
//     returns the plaintext
//   * random keys / blocks of every length: decrypt(encrypt(x)) == x,
//     latency 21 / 25 / 28 cycles
//   * the unused key words do not change an AES-128 / AES-192 result
//   * a start with the reserved key length 3: irq, nothing starts
//   * key write and start while busy -> irq, command ignored, result and
//     key unchanged; start in the cycle done is seen; key write and start
//     in the same idle cycle (the start uses the old key)
//   * reset while busy
// ============================================================================
`timescale 1ns/1ps
module CSE_tb;
  logic         clk = 1'b0, rst_n = 1'b0;
  logic         key_we = 1'b0;
  logic [2:0]   key_widx = 3'b0;
  logic [1:0]   key_len = 2'd0;
  logic [31:0]  key = 32'h0;
  logic         start = 1'b0, enc_dec = 1'b1;
  logic [127:0] din = 128'h0;
  wire          busy, done, irq;
  wire  [127:0] dout;
  int errors = 0;
  logic irq_seen = 0;

  CSE_top dut (
    .clk(clk), .rst_n(rst_n),
    .key_we(key_we), .key_widx(key_widx), .key(key),
    .start(start), .enc_dec(enc_dec), .key_len(key_len), .din(din),
    .busy(busy), .done(done), .dout(dout), .irq(irq)
  );

  always #5 clk = ~clk;
  always @(posedge clk) if (irq) irq_seen <= 1;
  // irq is a one-clock pulse exactly in the clock after a key write or a
  // start while busy (the violations); never otherwise
  logic irq_exp = 1'b0;
  always @(posedge clk or negedge rst_n)
    if (!rst_n) irq_exp <= 1'b0;
    else        irq_exp <= busy && (key_we || start) || start && key_len == 2'd3;
  always @(negedge clk)
    if (rst_n && irq !== irq_exp) begin
      errors++; $display("ERROR: irq %b, expected %b (time %0t)", irq, irq_exp, $time);
    end

  task automatic check(input bit cond, input string msg);
    if (!cond) begin errors++; $display("ERROR: %s (time %0t)", msg, $time); end
  endtask

  // an AES-128 key (words 0-3; key_len 0)
  task automatic load_key(input logic [127:0] k);
    load_key_n(2'd0, {k, 128'h0});
  endtask
  // a key of length kl (0, 1, 2 for 128, 192, 256 bits) from bit 255 down;
  // only the words the length uses are written
  task automatic load_key_n(input logic [1:0] kl, input logic [255:0] k);
    begin
      for (int i = 0; i < 4 + 2 * kl; i++) begin
        @(negedge clk); key_we = 1'b1; key_widx = 3'(i); key = k[255 - 32*i -: 32];
      end
      @(negedge clk); key_we = 1'b0;
      key_len = kl;
    end
  endtask

  // one operation; returns the result, checks the latency
  task automatic run_op(input logic enc, input logic [127:0] data, output logic [127:0] res);
    int t;
    begin
      @(negedge clk); start = 1'b1; enc_dec = enc; din = data;
      @(negedge clk); start = 1'b0; din = ~data;
      t = 1;
      while (done !== 1'b1 && t < 200) begin @(negedge clk); t++; end
      // start edge + 21 / 25 / 28 busy cycles
      check(t == (key_len == 2'd0 ? 22 : key_len == 2'd1 ? 26 : 29), $sformatf("latency %0d", t));
      res = dout;
    end
  endtask

  task automatic kat(input logic [127:0] k, input logic [127:0] p, input logic [127:0] c, input string tag);
    katn(2'd0, {k, 128'h0}, p, c, tag);
  endtask
  task automatic katn(input logic [1:0] kl, input logic [255:0] k, input logic [127:0] p,
                      input logic [127:0] c, input string tag);
    logic [127:0] r;
    begin
      load_key_n(kl, k);
      run_op(1, p, r); check(r === c, {tag, " encrypt"});
      run_op(0, c, r); check(r === p, {tag, " decrypt"});
    end
  endtask

  initial begin
    logic [127:0] r, k, p, c;
    repeat (3) @(negedge clk);
    check(!busy && !done && !irq && dout === 128'h0, "reset state");
    rst_n = 1;
    repeat (2) @(negedge clk);

    kat(128'h000102030405060708090a0b0c0d0e0f, 128'h00112233445566778899aabbccddeeff,
        128'h69c4e0d86a7b0430d8cdb78070b4c55a, "FIPS-197 C.1");
    kat(128'h0, 128'h0, 128'h66e94bd4ef8a2c3b884cfa59ca342b2e, "AESAVS zero");
    kat(128'h2b7e151628aed2a6abf7158809cf4f3c, 128'h6bc1bee22e409f96e93d7e117393172a,
        128'h3ad77bb40d7a3660a89ecaf32466ef97, "SP800-38A F.1.1");
    kat(128'hffffffffffffffffffffffffffffffff, 128'hffffffffffffffffffffffffffffffff,
        128'hbcbf217cb280cf30b2517052193ab979, "all ones");

    // AES-192 and AES-256
    katn(2'd1, {192'h000102030405060708090a0b0c0d0e0f1011121314151617, 64'h0},
         128'h00112233445566778899aabbccddeeff, 128'hdda97ca4864cdfe06eaf70a0ec0d7191, "FIPS-197 C.2");
    katn(2'd1, {192'h8e73b0f7da0e6452c810f32b809079e562f8ead2522c6b7b, 64'h0},
         128'h6bc1bee22e409f96e93d7e117393172a, 128'hbd334f1d6e45f25ff712a214571fa5cc, "SP800-38A F.1.3");
    katn(2'd2, 256'h000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f,
         128'h00112233445566778899aabbccddeeff, 128'h8ea2b7ca516745bfeafc49904b496089, "FIPS-197 C.3");
    katn(2'd2, 256'h603deb1015ca71be2b73aef0857d77811f352c073b6108d72d9810a30914dff4,
         128'h6bc1bee22e409f96e93d7e117393172a, 128'hf3eed1bdb5d2a03c064b5a7e3db181f8, "SP800-38A F.1.5");
    katn(2'd2, 256'h0, 128'h0, 128'hdc95c078a2408989ad48a21492842087, "AESAVS zero 256");
    katn(2'd2, '1, '1, 128'hd5f93d6d3311cb309f23621b02fbd5e2, "all ones 256");
    // the words a shorter key does not use change nothing
    load_key_n(2'd2, {128'h000102030405060708090a0b0c0d0e0f, 128'hFFFF_FFFF_FFFF_FFFF_FFFF_FFFF_FFFF_FFFF});
    key_len = 2'd0;
    run_op(1, 128'h00112233445566778899aabbccddeeff, c);
    check(c === 128'h69c4e0d86a7b0430d8cdb78070b4c55a, "AES-128 ignores key words 4-7");
    load_key_n(2'd2, 256'h000102030405060708090a0b0c0d0e0f1011121314151617_FFFFFFFF_FFFFFFFF);
    key_len = 2'd1;
    run_op(1, 128'h00112233445566778899aabbccddeeff, c);
    check(c === 128'hdda97ca4864cdfe06eaf70a0ec0d7191, "AES-192 ignores key words 6-7");

    // the reserved key length: irq, nothing starts
    key_len = 2'd3;
    @(negedge clk); start = 1; enc_dec = 1; @(negedge clk); start = 0;
    check(!busy && !done, "start with key_len 3 refused");
    repeat (2) @(negedge clk);
    key_len = 2'd0;

    // random round trips, every key length, with a different key each time
    for (int t = 0; t < 60; t++) begin
      logic [255:0] kk;
      kk = {$urandom, $urandom, $urandom, $urandom, $urandom, $urandom, $urandom, $urandom};
      p = {$urandom, $urandom, $urandom, $urandom};
      // key lengths 0 1 2 0 2 1: every change of length from one operation to the next
      load_key_n(t % 6 < 3 ? 2'(t % 6) : t % 6 == 3 ? 2'd0 : t % 6 == 4 ? 2'd2 : 2'd1, kk);
      run_op(1, p, c);
      run_op(0, c, r);
      check(r === p, "random round trip");
    end
    key_len = 2'd0;

    // violations while busy: ignored, irq
    load_key(128'h000102030405060708090a0b0c0d0e0f);
    irq_seen = 0;
    @(negedge clk); start = 1; enc_dec = 1; din = 128'h00112233445566778899aabbccddeeff;
    @(negedge clk); start = 0;
    repeat (3) @(negedge clk);
    key_we = 1; key_widx = 2; key = 32'hDEADBEEF; @(negedge clk); key_we = 0;
    repeat (3) @(negedge clk);
    key_len = 2'd3; start = 1; @(negedge clk); start = 0; key_len = 2'd0;   // reserved length while busy
    repeat (3) @(negedge clk);
    start = 1; enc_dec = 0; din = '1; @(negedge clk); start = 0;
    while (!done) @(negedge clk);
    check(dout === 128'h69c4e0d86a7b0430d8cdb78070b4c55a && irq_seen, "violations ignored with irq");
    // start right in the done cycle, with a key write in the same idle cycle:
    // the start uses the key as it was before the write
    key_we = 1; key_widx = 0; key = 32'hFFFFFFFF; start = 1; enc_dec = 0; din = 128'h69c4e0d86a7b0430d8cdb78070b4c55a;
    @(negedge clk); key_we = 0; start = 0;
    while (!done) @(negedge clk);
    check(dout === 128'h00112233445566778899aabbccddeeff, "start with key write: old key used");
    run_op(1, 128'h00112233445566778899aabbccddeeff, c);
    run_op(0, c, r);
    check(c !== 128'h69c4e0d86a7b0430d8cdb78070b4c55a && r === 128'h00112233445566778899aabbccddeeff,
          "the next operation uses the new key word");

    // reset while busy
    @(negedge clk); start = 1; enc_dec = 1; @(negedge clk); start = 0;
    repeat (8) @(negedge clk);
    rst_n = 0; @(negedge clk);
    check(!busy && !done && dout === 128'h0, "reset while busy");
    rst_n = 1; repeat (2) @(negedge clk);
    kat(128'h000102030405060708090a0b0c0d0e0f, 128'h00112233445566778899aabbccddeeff,
        128'h69c4e0d86a7b0430d8cdb78070b4c55a, "after reset");

    // decrypt of all-zero and all-ones blocks (inverse round trip:
    // encrypting the result gives the block back), consecutive decrypts
    // and consecutive encrypts
    begin : dir_classes
      logic [127:0] r0, r1, e;
      load_key(128'h2b7e151628aed2a6abf7158809cf4f3c);
      run_op(0, 128'h0, r0);
      run_op(0, '1, r1);
      run_op(1, r0, e); check(e === 128'h0, "decrypt(0) inverse round trip");
      run_op(1, r1, e); check(e === '1, "decrypt(1s) inverse round trip");
    end

    if (errors == 0) $display("TEST PASSED: CSE");
    else             $display("TEST FAILED: %0d errors", errors);
    $finish;
  end

  initial begin
    repeat (200) #1000;
    $display("TEST FAILED: TIMEOUT"); $finish;
  end
endmodule
