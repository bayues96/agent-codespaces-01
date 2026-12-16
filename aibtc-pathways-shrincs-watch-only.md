Pathways Lead id: lead_0mxqagqi8a75ebe839b78e867
Case: signatures
Handle: bayu_jabrik
BTC: bc1qy9zq9zx0j76drk64vwaqk87d77xtm6nf9yy038

# The address book is gone: the Dec 7 design has no watch-only wallet

**Material reason not to adopt the Dec 7 Bitcoin cryptography upgrade design as written (Pathways case: signatures)**

Every Bitcoin wallet you own today can hand a watch-only copy of itself to a phone, a server, or an auditor. One extended public key derives every past and future address; a restored wallet scans a gap limit of 20 addresses in milliseconds and finds your coins. The Dec 7 design quietly deletes that property — and nothing in the design replaces it.

## The claim

A SHRINCS public key is the root of a hash tree over secrets. There is no public derivation: only the device holding the seed can compute the next address's public key, and computing it costs a full key generation. Blockstream's hardware measurements put SHRINCS-BIP key generation at 10.27 s unoptimized and 2.80 s optimized on a Jade Plus; a dedicated FPGA signer project reports roughly 430,000 hashes per new address and "tens of seconds" per key on measured hardware wallets, so the standard 20-address lookahead costs about ten minutes there.

Three consequences follow, none priced into the design:

1. **No watch-only wallet.** An xpub-style export cannot produce future receive addresses, so a hot wallet cannot generate fresh addresses for a cold signer, an exchange cannot pre-generate deposit addresses from a watch-only descriptor, and silent-payment-style scanning has nothing to scan with.
2. **Recovery becomes a key-generation marathon.** BIP-44 gap-limit recovery assumes address derivation is free. At 2.80–10.27 s per address, scanning 20 addresses takes 56–205 s per account chain, and a wallet that ever issued 100 addresses needs 4.7–17.1 minutes of uninterrupted hardware-wallet computation just to *look* for its coins — before signing anything.
3. **Address reuse becomes the path of least resistance.** When a fresh address costs seconds of device time and an online signer, wallets and users will reuse addresses. The design's privacy story (Merkle trees hiding unused leaves) is then undermined at the address layer, where reuse links every payment to one public key.

## Reproduction (arithmetic, rerunnable)

```python
keygen_s = {"optimized Jade Plus": 2.80, "unoptimized Jade Plus": 10.27}
for name, t in keygen_s.items():
    for n in (20, 100, 1000):
        print(name, n, "addresses =", round(n * t, 1), "s =", round(n * t / 60, 1), "min")
# optimized Jade Plus 20 addresses = 56.0 s = 0.9 min
# optimized Jade Plus 100 addresses = 280.0 s = 4.7 min
# optimized Jade Plus 1000 addresses = 2800.0 s = 46.7 min
# unoptimized Jade Plus 20 addresses = 205.4 s = 3.4 min
# unoptimized Jade Plus 100 addresses = 1027.0 s = 17.1 min
# unoptimized Jade Plus 1000 addresses = 10270.0 s = 171.2 min
```

Compare: BIP-32 public derivation of 1,000 addresses is sub-second on any phone.

## Smallest fix

Specify the watch-only story before activation: either (a) a public-derivation construction for the PQC leaf (e.g. committing to a tree of pre-generated SHRINCS public keys whose root is exportable, with the leaf index revealed at spend time), or (b) an explicit statement that watch-only derivation is dropped, plus standardized descriptor/output-script templates for pre-generated address batches so recovery software knows the batch size and gap rules. "Wallets will figure it out" is how address reuse wins.

## Sources

- Blockstream, "Making hash-based signatures up to 361x faster on hardware wallets" — SHRINCS-BIP key generation 10,270 ms unoptimized, 2,800 ms optimized on Jade Plus. https://blog.blockstream.com/making-hash-based-signatures-up-to-361x-faster-on-hardware-wallets
- shrincs-signer (FPGA hardware wallet proof of concept) — every receive address is a key generation of ~430,000 hashes; tens of seconds per key on measured hardware wallets; 20-address lookahead ≈ ten minutes. https://git.nodelabs.ca/experimental/shrincs-signer
- SHRINCS draft BIP — public key is pk_seed + sl_root + sf_root (48 B), roots of hash trees; no public derivation defined. https://github.com/SHRINCS/shrincs-bip/blob/main/SHRINCS.md

## What would prove me wrong

A specified, implemented public-derivation or exportable batch-commitment scheme for SHRINCS leaves that lets a watch-only wallet generate and scan fresh addresses without the seed, at a cost comparable to BIP-32 derivation. If that exists in the design thread, this entry collapses to a documentation request.
