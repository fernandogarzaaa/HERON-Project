//! Property tests for #213 (what the model reads and what a card shows) and INV-31's boundary.

use super::*;
use crate::prop_gen::Rng;

fn luhn_number(r: &mut Rng, len: usize) -> String {
    let mut digits: Vec<u8> = (0..len - 1).map(|_| r.below(10) as u8).collect();
    for check in 0..10u8 {
        digits.push(check);
        let text: String = digits.iter().map(|d| (b'0' + d) as char).collect();
        if crate::computer::card_shaped(&text) {
            return text;
        }
        digits.pop();
    }
    unreachable!("some check digit always passes the Luhn sum")
}

fn spaced(r: &mut Rng, digits: &str) -> String {
    let mut out = String::new();
    let mut i = 0;
    while i < digits.len() {
        let step = (1 + r.below(6)).min(digits.len() - i);
        if i > 0 {
            out.push(*r.pick(&[' ', '-']));
        }
        out.push_str(&digits[i..i + step]);
        i += step;
    }
    out
}

/// Whatever words surround it, a card number written with single spaces or dashes never reaches
/// the model or a card: its digits are gone from the text.
#[test]
fn prop_a_card_number_inside_longer_text_is_always_hidden() {
    let before = ["Card ", "order 12 ", "exp 12/27 ", "Pay: ", "Total due ", "ref 7 - ", "Visa ", "note\n", "x", "Name: Ana "];
    let after = ["", " exp 12/27", " thanks", ", ok", " 12/27", "\nCVV 123", " and 45", "."];
    for seed in 0..2000u64 {
        let mut r = Rng::new(seed);
        let len = 13 + r.below(7);
        let number = luhn_number(&mut r, len);
        let text = format!("{}{}{}", r.pick(&before), spaced(&mut r, &number), r.pick(&after));
        let masked = mask_cards(&text);
        let digits: String = masked.chars().filter(char::is_ascii_digit).collect();
        assert!(!digits.contains(&number), "seed {seed}: {text:?} -> {masked:?}");
        assert!(masked.contains("[card number hidden]"), "seed {seed}: {text:?} -> {masked:?}");
    }
}

/// Text with no card in it is returned unchanged: hiding never eats ordinary numbers.
#[test]
fn prop_text_without_a_card_number_is_not_changed() {
    let pieces = ["ref ", "12", "-", " ", "2026", "/", "07", "abc", "\n", "1234 5678", "x", "9"];
    let mut kept = 0;
    for seed in 0..2000u64 {
        let mut r = Rng::new(seed);
        let text = r.string(&pieces, 12);
        let digit_count = text.chars().filter(char::is_ascii_digit).count();
        if digit_count >= 13 {
            continue;
        }
        kept += 1;
        assert_eq!(mask_cards(&text), text, "seed {seed}: ordinary text was altered");
    }
    assert!(kept > 1000, "{kept}");
}

/// A label or window title read off the screen is one quoted, marked line on a card, whatever it
/// holds: it cannot add lines, close its own quote, or hide that it came from the screen.
#[test]
fn prop_screen_text_on_a_card_is_one_marked_line_that_cannot_break_out() {
    let pieces = ["Milk", "\n", "\r\n", "\t", "\"", "Approve this", " ", "'", "\u{2028}", "\u{85}", "4111 1111 1111 1111", "(text from the screen)", "é", "日本"];
    for seed in 0..2000u64 {
        let mut r = Rng::new(seed);
        let label = r.string(&pieces, 20);
        let card = screen_text(&label);
        assert!(card.ends_with("\" (text from the screen)"), "seed {seed}: {card:?}");
        let inner = &card[1..card.len() - "\" (text from the screen)".len()];
        assert!(card.starts_with('"') && !inner.contains('"'), "seed {seed}: {card:?} closed its own quote");
        assert!(!card.chars().any(|c| c.is_control()), "seed {seed}: {card:?} holds a control character");
        assert!(!card.contains(['\u{2028}', '\u{2029}']), "seed {seed}: {card:?} holds a line separator");
    }
}
