//! Bounded proofs of invariants the core relies on but no type enforces. Run with
//! `cargo kani --harness <name>`. Inventory: orchestrate/heron-fixall/invariants.md.

use crate::computer::bridge::{clamp_limits, MAX_MINUTES, MAX_STEPS};
use crate::computer::card_shaped;
use crate::permissions::is_private_ip;
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};

fn v4(bits: u32) -> Ipv4Addr {
    Ipv4Addr::from(bits)
}

/// INV-60: an IPv4 address and its IPv4-mapped IPv6 form (::ffff:a.b.c.d) get the same answer.
#[kani::proof]
fn private_ip_mapped_v6_agrees_with_v4() {
    let a = v4(kani::any());
    let private = is_private_ip(&IpAddr::V4(a));
    kani::cover!(private);
    kani::cover!(!private);
    assert_eq!(private, is_private_ip(&IpAddr::V6(a.to_ipv6_mapped())));
}

/// INV-61: NAT64 (64:ff9b::/96) and 6to4 (2002:a.b.c.d::/48) disguise no internal IPv4 address.
#[kani::proof]
fn private_ip_nat64_and_6to4_agree_with_v4() {
    let a = v4(kani::any());
    let o = a.octets();
    let hi = u16::from_be_bytes([o[0], o[1]]);
    let lo = u16::from_be_bytes([o[2], o[3]]);
    let nat64 = Ipv6Addr::new(0x64, 0xff9b, 0, 0, 0, 0, hi, lo);
    let tail: [u16; 5] = kani::any();
    let six_to_four = Ipv6Addr::new(0x2002, hi, lo, tail[0], tail[1], tail[2], tail[3], tail[4]);
    let want = is_private_ip(&IpAddr::V4(a));
    kani::cover!(want);
    kani::cover!(!want);
    assert_eq!(is_private_ip(&IpAddr::V6(nat64)), want);
    assert_eq!(is_private_ip(&IpAddr::V6(six_to_four)), want);
}

/// INV-62: every loopback, private, link-local and CGNAT IPv4 address is refused.
#[kani::proof]
fn private_ip_refuses_internal_v4_ranges() {
    let a = v4(kani::any());
    let o = a.octets();
    let internal = o[0] == 127 || o[0] == 10 || (o[0] == 172 && (16..32).contains(&o[1])) || (o[0] == 192 && o[1] == 168) || (o[0] == 169 && o[1] == 254) || (o[0] == 100 && (64..128).contains(&o[1]));
    kani::cover!(internal);
    if internal {
        assert!(is_private_ip(&IpAddr::V4(a)));
    }
}

/// INV-63: every ULA (fc00::/7), link-local (fe80::/10), loopback and unspecified IPv6 address is refused.
#[kani::proof]
fn private_ip_refuses_internal_v6_ranges() {
    let seg: [u16; 8] = kani::any();
    let a = Ipv6Addr::new(seg[0], seg[1], seg[2], seg[3], seg[4], seg[5], seg[6], seg[7]);
    let internal = (seg[0] & 0xfe00) == 0xfc00 || (seg[0] & 0xffc0) == 0xfe80 || a == Ipv6Addr::LOCALHOST || a == Ipv6Addr::UNSPECIFIED;
    kani::cover!(internal);
    if internal {
        assert!(is_private_ip(&IpAddr::V6(a)));
    }
}

/// INV-64: a computer-use permit's limits are always inside [1, cap], whatever the model asked for.
#[kani::proof]
fn clamp_limits_stays_inside_the_caps() {
    let steps: Option<i64> = kani::any();
    let minutes: Option<i64> = kani::any();
    let (s, m) = clamp_limits(steps, minutes, kani::any(), kani::any());
    kani::cover!(steps.is_some_and(|x| x > MAX_STEPS as i64));
    assert!((1..=MAX_STEPS).contains(&s));
    assert!((1..=MAX_MINUTES).contains(&m));
}

fn luhn_reference(digits: &[u8]) -> bool {
    let mut sum = 0u32;
    for (i, d) in digits.iter().rev().enumerate() {
        let d = *d as u32;
        sum += if i % 2 == 1 { (d * 2) / 10 + (d * 2) % 10 } else { d };
    }
    sum % 10 == 0
}

/// INV-65: `card_shaped` is exactly "13 to 19 ASCII digits passing Luhn" over digit-only text.
/// Bounded at 16 characters (the common card length); the digit-count gate is checked separately.
#[kani::proof]
#[kani::unwind(18)]
fn card_shaped_matches_luhn_on_16_digits() {
    let raw: [u8; 16] = kani::any();
    for d in raw {
        kani::assume(d <= 9);
    }
    let text: [u8; 16] = raw.map(|d| b'0' + d);
    let s = std::str::from_utf8(&text).unwrap();
    let card = card_shaped(s);
    kani::cover!(card);
    kani::cover!(!card);
    assert_eq!(card, luhn_reference(&raw));
}

/// INV-66: twelve digits (one short of the shortest card) are never card-shaped, whatever they are.
#[kani::proof]
#[kani::unwind(14)]
fn card_shaped_needs_thirteen_digits() {
    let raw: [u8; 12] = kani::any();
    for d in raw {
        kani::assume(d <= 9);
    }
    let text: [u8; 12] = raw.map(|d| b'0' + d);
    let s = std::str::from_utf8(&text).unwrap();
    kani::cover!(luhn_reference(&raw));
    assert!(!card_shaped(s));
}
