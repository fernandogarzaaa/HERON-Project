//! Every statement here is made up.

use super::read::{csv, issuer, lines, LAYOUT, NO_DIRECTION};
use super::*;
use crate::tools::Tool;

const WALLET: &[u8] = include_bytes!("../../../tests/fixtures/documents/wallet_statement_locked.pdf");

fn day(text: &str) -> NaiveDate {
    NaiveDate::parse_from_str(text, "%Y-%m-%d").unwrap()
}

fn page(text: &str) -> Vec<String> {
    text.lines().map(|l| l.trim().to_string()).filter(|l| !l.is_empty()).collect()
}

fn short(rows: &[Row]) -> Vec<(String, i64, bool)> {
    rows.iter().map(|r| (r.day.to_string(), r.cents, r.sure)).collect()
}

fn home() -> (tempfile::TempDir, Store) {
    (tempfile::tempdir().unwrap(), Store::in_memory().unwrap())
}

fn text_file<'a>(text: &str, name: &'a str, account: &'a str) -> File<'a> {
    File { bytes: text.as_bytes().to_vec(), name, password: "", account }
}

#[test]
fn a_locked_wallet_pdf_is_read_in_full_and_its_balances_add_up() {
    let (home, store) = home();
    let file = |password| File { bytes: WALLET.to_vec(), name: "history.pdf", password, account: "" };
    assert_eq!(add(&store, home.path(), &file("")).unwrap_err().to_string(), "This file is locked. Type its password.");
    assert_eq!(add(&store, home.path(), &file("wrong1234")).unwrap_err().to_string(), "That password doesn't open this file.");
    let added = add(&store, home.path(), &file("delacruz0002")).unwrap();
    assert_eq!((added.account.as_str(), added.added, added.known, added.skipped, added.unsure, added.adds_up), ("GCash", 28, 0, 0, 0, true));
    let a = list(&store, home.path()).unwrap().remove(0);
    assert_eq!(a.rows.last().unwrap().balance, Some(1_778_348));
    assert_eq!(100_000 + a.rows.iter().map(|r| r.cents).sum::<i64>(), 1_778_348, "opening balance, plus what moved, is the closing one");
    assert_eq!(a.months().iter().map(|m| (m.month.as_str(), m.rows)).collect::<Vec<_>>(), [("2026-05", 14), ("2026-04", 14)]);
    let transfer = a.rows.iter().find(|r| r.what.starts_with("Transfer")).unwrap();
    assert!(transfer.cents < 0 && transfer.what.contains("••0001") && transfer.what.contains("••0002"), "{transfer:?}");
    let load = a.rows.iter().find(|r| r.what.starts_with("Buy Load")).unwrap();
    assert_eq!(load.what, "Buy Load Transaction for ••0002 ••0003", "the number it was for, then the reference");
    assert!(!a.rows.iter().any(|r| r.what.contains("0917")), "a phone number is kept only by its end");
}

#[test]
fn the_newer_lock_opens_too() {
    let (home, store) = home();
    let bytes = include_bytes!("../../../tests/fixtures/documents/wallet_statement_aes256.pdf").to_vec();
    let added = add(&store, home.path(), &File { bytes, name: "history.pdf", password: "delacruz0002", account: "" }).unwrap();
    assert_eq!((added.added, added.adds_up), (28, true));
}

#[test]
fn nothing_readable_is_left_in_the_database_and_the_password_is_nowhere() {
    let (home, store) = home();
    add(&store, home.path(), &File { bytes: WALLET.to_vec(), name: "history.pdf", password: "delacruz0002", account: "" }).unwrap();
    let all = store.kv_with_prefix("").unwrap();
    assert!(all.iter().filter(|(k, _)| k.starts_with(ACCOUNTS)).all(|(_, v)| crate::fieldcrypt::is_sealed(v)));
    assert!(!all.iter().any(|(_, v)| v.contains("Meralco") || v.contains("GCash") || v.contains("delacruz")));
}

#[test]
fn a_bank_statement_with_the_newest_row_first_and_no_years_is_read() {
    let s = lines(&page(
        "Bank of the Philippine Islands
         Statement of Account
         Period: DEC 15, 2026 - JAN 14, 2027
         DATE DESCRIPTION DEBIT CREDIT BALANCE
         JAN 10 ATM WITHDRAWAL GCASH 1,000.00 9,500.00
         JAN 02 INTEREST EARNED 500.00 10,500.00
         DEC 20 BILLS PAYMENT MERALCO 2,000.00 10,000.00
         DEC 16 FUND TRANSFER 7,000.00 12,000.00",
    ))
    .unwrap();
    assert_eq!(s.issuer, Some("BPI"), "a wallet named in a row is not whose statement it is");
    let sums = short(&s.rows);
    // The oldest row has no balance before it, so which way it went is not claimed.
    assert_eq!(sums, [("2026-12-16".into(), 700_000, false), ("2026-12-20".into(), -200_000, true), ("2027-01-02".into(), 50_000, true), ("2027-01-10".into(), -100_000, true)]);
    assert!(!s.adds_up);
}

#[test]
fn a_row_that_does_not_follow_is_shown_and_not_counted() {
    let mut text = String::from("GCash\nSTARTING BALANCE 100.00\n");
    for n in 1..=10 {
        // The fourth row's amount is not what its balance moved by.
        let amount = if n == 4 { 99 } else { 10 };
        text.push_str(&format!("2026-05-{n:02} 08:00 AM Cash-in {amount}.00 {}.00\n", 100 + n * 10));
    }
    text.push_str("ENDING BALANCE 200.00\n");
    let s = lines(&page(&text)).unwrap();
    assert_eq!(s.rows.iter().filter(|r| !r.sure).map(|r| r.day).collect::<Vec<_>>(), [day("2026-05-04")]);
    assert!(!s.adds_up);
    let a = Account { id: String::new(), name: String::new(), currency: "PHP".into(), rows: s.rows };
    assert_eq!((a.months()[0].money_in, a.months()[0].rows), (9_000, 10));
}

#[test]
fn what_is_no_statement_is_refused() {
    for text in ["Dear customer,\nthank you for your letter.", "2026-05-01 Lunch 10.00 20.00\n2026-05-02 Dinner 30.00 45.00\n2026-05-03 Tea 1.00 99.00", "01/05/2026 Invoice 1,000.00"] {
        assert_eq!(lines(&page(text)), Err(LAYOUT), "{text}");
    }
    assert_eq!(csv("Name,Colour\nHeron,grey"), Err(LAYOUT));
    assert_eq!(csv("Date,Description,Amount\n05/01/2026,Lunch,100.00"), Err(NO_DIRECTION));
}

#[test]
fn csv_files_are_read_by_their_column_names() {
    let two = "UnionBank of the Philippines\n\nTransaction Date,Description,Debit,Credit,Running Balance\n05/01/2026,\"Lunch, team\",\"1,250.50\",,\"8,749.50\"\n05/13/2026,Salary,,\"30,000.00\",\"38,749.50\"\n";
    let s = csv(two).unwrap();
    assert_eq!((s.issuer, short(&s.rows)), (Some("UnionBank"), vec![("2026-05-01".into(), -125_050, true), ("2026-05-13".into(), 3_000_000, true)]));
    assert_eq!(s.rows[0].what, "Lunch, team");
    // Signed, with the day first: the 13th can't be a month.
    let s = csv("Date;Details;Amount\n13/05/2026;Coffee;-150.00\n02/05/2026;Refund;20\n").unwrap();
    assert_eq!(short(&s.rows), [("2026-05-02".into(), 2_000, true), ("2026-05-13".into(), -15_000, true)]);
    // A word says which way.
    let s = csv("Date,Particulars,Amount,Debit/Credit,Currency\n2026-05-02,Card,20.00,DR,USD\n2026-05-03,Refund,5.00,CR,USD\n").unwrap();
    assert_eq!((s.currency.as_str(), short(&s.rows)), ("USD", vec![("2026-05-02".into(), -2_000, true), ("2026-05-03".into(), 500, true)]));
    // Only the balance says it. The first row's way stays open.
    let s = csv("Date,Remarks,Amount,Balance\n2026-05-02,A,20.00,100.00\n2026-05-03,B,5.00,95.00\n2026-05-04,C,10.00,105.00\n").unwrap();
    assert_eq!(short(&s.rows), [("2026-05-02".into(), 2_000, false), ("2026-05-03".into(), -500, true), ("2026-05-04".into(), 1_000, true)]);
}

#[test]
fn files_that_overlap_count_each_payment_once_and_twins_twice() {
    let (home, store) = home();
    let head = "Date,Description,Debit,Credit\n";
    let may = format!("{head}2026-05-01,Jeep,13.00,\n2026-05-01,Jeep,13.00,\n2026-05-20,Pay,,500.00\n");
    let june = format!("{head}2026-05-20,Pay,,500.00\n2026-06-01,Jeep,13.00,\n");
    let first = add(&store, home.path(), &text_file(&may, "maya_may.csv", "")).unwrap();
    assert_eq!((first.account.as_str(), first.added), ("Maya", 3), "the file's name says whose it is");
    assert_eq!(add(&store, home.path(), &text_file(&may, "maya_may.csv", "")).unwrap().added, 0);
    let second = add(&store, home.path(), &text_file(&june, "june.csv", "maya")).unwrap();
    assert_eq!((second.added, second.known, second.id == first.id), (1, 1, true));
    let all = list(&store, home.path()).unwrap();
    assert_eq!((all.len(), all[0].rows.len()), (1, 4));
    remove(&store, &first.id).unwrap();
    assert!(list(&store, home.path()).unwrap().is_empty());
    assert!(remove(&store, &first.id).is_err());
}

#[test]
fn long_numbers_are_kept_only_by_their_end_however_they_are_written() {
    let what = |text: &str| csv(&format!("Date,Description,Debit,Credit\n2026-05-01,{text},13.00,\n")).unwrap().rows[0].what.clone();
    for number in ["09170000002", "0917 000 0002", "+63 917 000 0002", "0917-000-0002", "1234 5678 9012 0002"] {
        assert_eq!(what(&format!("To {number} Ana")), "To ••0002 Ana", "{number}");
    }
    assert_eq!(what("Rent for 12 2026"), "Rent for 12 2026");
}

#[test]
fn an_account_goes_by_a_name_and_never_by_its_number() {
    let (home, store) = home();
    let text = "Date,Description,Debit,Credit\n2026-05-01,Jeep,13.00,\n";
    let why = |name, account| add(&store, home.path(), &text_file(text, name, account)).unwrap_err().to_string();
    assert!(why("export.csv", "").contains("Type the name of the account"));
    assert!(why("export.csv", "0012-3456-78").contains("not its number"));
    assert!(why("export.exe", "BDO").contains("PDF or a CSV"));
    assert_eq!(issuer("Mayat visits Bdoor"), None, "only whole words name a bank");
}

#[tokio::test]
async fn a_conversation_sees_statements_only_after_the_owner_allows_it() {
    let (home, store) = home();
    add(&store, home.path(), &File { bytes: WALLET.to_vec(), name: "history.pdf", password: "delacruz0002", account: "" }).unwrap();
    let mut ctx = crate::permissions::test_ctx(false);
    ctx.store = store.clone();
    ctx.cfg = std::sync::Arc::new(Config { home: home.path().into(), ..(*ctx.cfg).clone() });
    let tool = tool::tools().remove(0);
    let ask = |args: serde_json::Value| { let (tool, ctx) = (&tool, &ctx); async move { tool.call(&args, ctx).await.unwrap() } };
    let off = ask(serde_json::json!({})).await;
    assert!(off.contains("has not allowed") && !off.contains("GCash") && !off.contains("PHP"), "{off}");
    crate::money::save_settings(&store, &crate::money::Settings { statements: true, ..Default::default() }).unwrap();
    let may = ask(serde_json::json!({"from": "2026-05", "to": "2026-05", "words": "meralco"})).await;
    assert!(may.contains("2026-05: in PHP 0, out PHP 7037.01, 3 rows"), "{may}");
    assert!(!may.contains("2026-04:") && !may.contains("- 2026-04") && !may.contains("Shopee"), "{may}");
    assert!(ask(serde_json::json!({"account": "bdo"})).await.contains("Nothing fits"));
}
