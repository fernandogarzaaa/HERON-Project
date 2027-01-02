//! Property-based tests for remote approval cryptographic binding, domain separation,
//! per-hour rate limiting, and pairing digit derivation.

use super::*;
use crate::prop_gen::Rng;
use ring::rand::SystemRandom;
use ring::signature::{EcdsaKeyPair, KeyPair, ECDSA_P256_SHA256_ASN1_SIGNING};

fn random_card_bytes(rng: &mut Rng, i: usize) -> Vec<u8> {
    let tools = ["shell", "write_file", "send_email", "mcp__alpaca__submit_order", "web_fetch"];
    let effects = ["write", "exec", "external", "sensitive-write", "network"];
    let card = Card {
        v: 1,
        computer: format!("fp-{:016x}", rng.next()),
        phone: format!("phone-{}", rng.below(10)),
        kind: if rng.below(2) == 0 { "live".into() } else { "parked".into() },
        id: format!("id-{i}-{}", rng.below(1000)),
        session: format!("sess-{}", rng.below(20)),
        nonce: format!("nonce-{:016x}", rng.next()),
        until: 1_700_000_000 + (rng.below(10_000) as i64),
        tool: (*rng.pick(&tools)).into(),
        effect: (*rng.pick(&effects)).into(),
        tainted: rng.below(2) == 1,
        folder: "/workspace/test".into(),
        target: if rng.below(2) == 0 { Some("https://example.com".into()) } else { None },
        args_hash: format!("{:016x}{:016x}", rng.next(), rng.next()),
        who: "Heron".into(),
        says: Some(format!("Action #{i}")),
        text: format!("args={i}"),
        warnings: if rng.below(2) == 0 { vec!["Cannot be undone".into()] } else { vec![] },
    };
    serde_json::to_vec(&card).unwrap()
}

#[test]
fn prop_signed_approval_binding_rejects_any_tampering_or_domain_confusion() {
    let seed = 0x5349_474E_4544_0001u64;
    let mut rng = Rng::new(seed);
    let sys = SystemRandom::new();
    let prefixes: [&[u8]; 3] = [ENROL, APPROVE, CALL];

    // Generate 3 distinct P-256 keys once (fast, realistic)
    let keys: Vec<(EcdsaKeyPair, String)> = (0..3)
        .map(|_| {
            let pkcs8 = EcdsaKeyPair::generate_pkcs8(&ECDSA_P256_SHA256_ASN1_SIGNING, &sys).unwrap();
            let kp = EcdsaKeyPair::from_pkcs8(&ECDSA_P256_SHA256_ASN1_SIGNING, pkcs8.as_ref(), &sys).unwrap();
            let pub_b64 = BASE64.encode(kp.public_key().as_ref());
            (kp, pub_b64)
        })
        .collect();

    for i in 0..120 {
        let key_idx = rng.below(keys.len());
        let other_idx = (key_idx + 1) % keys.len();
        let (kp, pub_b64) = &keys[key_idx];
        let (_, other_pub_b64) = &keys[other_idx];

        let prefix_idx = rng.below(prefixes.len());
        let prefix = prefixes[prefix_idx];
        let other_prefix = prefixes[(prefix_idx + 1) % prefixes.len()];

        let payload = random_card_bytes(&mut rng, i);
        let msg = [prefix, payload.as_slice()].concat();
        let sig = BASE64.encode(kp.sign(&sys, &msg).unwrap());

        // 1. Exact binding MUST verify
        assert!(
            signature_holds(pub_b64, prefix, &payload, &sig),
            "seed={seed} iter={i}: valid signature failed to verify"
        );

        // 2. Domain separation: swapping prefix MUST reject
        assert!(
            !signature_holds(pub_b64, other_prefix, &payload, &sig),
            "seed={seed} iter={i}: cross-domain prefix was accepted"
        );

        // 3. Wrong public key MUST reject
        assert!(
            !signature_holds(other_pub_b64, prefix, &payload, &sig),
            "seed={seed} iter={i}: wrong public key was accepted"
        );

        // 4. Tampering with ANY single bit of the serialized card MUST reject
        let mut tampered = payload.clone();
        let pos = rng.below(tampered.len());
        tampered[pos] ^= 1u8 << (rng.below(8) as u8);
        assert!(
            !signature_holds(pub_b64, prefix, &tampered, &sig),
            "seed={seed} iter={i}: tampered card byte at {pos} was accepted"
        );

        // 5. Corrupting signature bytes MUST reject
        let mut bad_sig = BASE64.decode(&sig).unwrap();
        let spos = rng.below(bad_sig.len());
        bad_sig[spos] ^= 0xFF;
        assert!(
            !signature_holds(pub_b64, prefix, &payload, &BASE64.encode(&bad_sig)),
            "seed={seed} iter={i}: corrupted signature was accepted"
        );
    }
}

#[test]
fn prop_cards_hourly_rate_limit_never_exceeds_max_an_hour() {
    let seed = 0x5349_474E_4544_0002u64;
    let mut rng = Rng::new(seed);

    for trial in 0..80 {
        let mut cards = Cards::default();
        let mut now: i64 = 1_700_000_000;
        let mut admitted: Vec<i64> = Vec::new();
        let phone = format!("phone-{trial}");

        for step in 0..60 {
            // Advance time by 0..600s
            now += rng.below(600) as i64;
            let ok = cards.count(&phone, now);
            let in_window_before = admitted.iter().filter(|&&t| now - t < 3600).count();
            if ok {
                assert!(
                    in_window_before < MAX_AN_HOUR,
                    "seed={seed} trial={trial} step={step}: admitted when {in_window_before} already in 1h window"
                );
                admitted.push(now);
            } else {
                assert!(
                    in_window_before >= MAX_AN_HOUR,
                    "seed={seed} trial={trial} step={step}: rejected when only {in_window_before} in 1h window"
                );
            }
        }

        // After advancing past 3600s, capacity MUST recover
        assert!(
            cards.count(&phone, now + 3601),
            "seed={seed} trial={trial}: rate limiter failed to recover after 3601s"
        );
    }
}

#[test]
fn prop_pairing_digits_always_six_ascii_digits_and_deterministic() {
    let seed = 0x5349_474E_4544_0003u64;
    let mut rng = Rng::new(seed);

    for i in 0..200 {
        let computer = format!("comp-{:x}", rng.next());
        let phone = format!("phone-{:x}", rng.next());
        let pubkey: Vec<u8> = (0..65).map(|_| (rng.next() & 0xFF) as u8).collect();
        let salt: Vec<u8> = (0..32).map(|_| (rng.next() & 0xFF) as u8).collect();

        let msg = enrol_message(&computer, &phone, &pubkey);
        let d1 = digits(&msg, &salt);
        let d2 = digits(&msg, &salt);

        assert_eq!(d1, d2, "seed={seed} iter={i}: digits not deterministic");
        assert_eq!(d1.len(), 6, "seed={seed} iter={i}: expected 6 digits, got {d1}");
        assert!(
            d1.bytes().all(|b| b.is_ascii_digit()),
            "seed={seed} iter={i}: non-ASCII digit in {d1}"
        );
    }
}
