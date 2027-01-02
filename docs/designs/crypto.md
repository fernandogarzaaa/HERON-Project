# Crypto accounts

Code: `src/crypto/`, `src/server/crypto.rs`. User text: [features/crypto.md](../features/crypto.md). Everything read online was read on 2027-01-02.

## Shape

One `Account` for all: an exchange with a key, or a wallet with a public address. `net.rs` is the one way out: HTTPS, a fixed list of hosts, no redirects.
To add an exchange, add a `Platform` with `check_key`, `holdings` and `history`. To let Heron trade there, also give it a `Dialect`.

| File | What |
|---|---|
| `exchange.rs` | Keys, amounts, past trades, orders |
| `wallet.rs` | Addresses and what is at them |
| `market.rs` | Figures from daily prices |
| `swap.rs` | Swaps the owner signs in their wallet |
| `trade.rs` | Previews, limits, practice money, placing |
| `run.rs` | Looking again, price alerts, notices |

## Rules

| Rule | Why |
|---|---|
| A key that may withdraw, transfer, borrow or trade futures is refused, and so is one whose exchange does not say | A stolen key can then not empty an account |
| Where Heron only looks, a key that may trade is refused | It would be a risk for nothing |
| Recovery phrases and private keys are refused before anything else | Heron never needs one |
| `place_crypto_trade` takes only the number of a stored preview | The card and the order can't differ |
| The order is a limit order that is filled at once or cancelled, 0.5% from the price at most | The total on the card is the most it can cost, and nothing stays open |
| The preview is removed before the order is sent, and the trade is on record first | A second yes, or a crash, can't send it twice |
| A lost answer is looked up by the order's own id. Until it is known the trade counts against the limit | Sending it again could buy twice |
| An order the exchange does not know after a minute never arrived | It is refused once its time stamp is ten seconds old |
| Refused in a conversation with outside content, from a phone, a channel, a schedule, another agent or Heron's own work (`trade::refused`) | A web page must not be able to start a trade |
| No standing yes covers a trade, in any mode | The owner decides each one |
| Settings that can't be read stop trading | An unread limit is no limit |

What the tools return is numbers, cleaned coin names (capital letters and digits, 12 at most) and Heron's own words. So it is not marked as outside content;
marked, every look would block the trade that follows. A token's long name and description go nowhere.

Accounts, previews and trades are sealed with the database's key. Nothing under `crypto:` goes into a backup for another computer, and an older copy of the database
does not bring back older limits.

## What was read

Interfaces: [Coins.ph](https://docs.coins.xyz/rest-api), [Binance](https://developers.binance.com/docs/binance-spot-api-docs/rest-api), [Kraken](https://docs.kraken.com/api/),
[Coinbase](https://docs.cdp.coinbase.com/coinbase-app/advanced-trade-apis/rest-api), [OKX](https://www.okx.com/docs-v5/en/), [Bybit](https://bybit-exchange.github.io/docs/v5/intro),
[Jupiter](https://dev.jup.ag/docs), [DexScreener](https://docs.dexscreener.com/api/reference), [Phantom links](https://docs.phantom.com/phantom-deeplinks/deeplinks-ios-and-android).
USDC contracts are from [Circle](https://developers.circle.com/stablecoins/usdc-contract-addresses), USDT contracts from [CoinGecko](https://coingecko.com/learn/how-to-add-usdt-to-metamask). USDT on Polygon is
left out because its contract was not confirmed.

Philippines:

- [Licensed platforms and the SEC's warnings](https://bitpinas.com/learn-how-to-guides/ph-crypto-exchange-directory/): Coins.ph is licensed. The SEC warned about OKX, Bybit, Kraken and others in August 2025.
- [Binance opens again there](https://coingape.com/binance-website-now-fully-accessible-across-pldt-and-globe-networks-in-the-philippines/), without a license. [Its local partner](https://bitpinas.com/cryptocurrency/bst-binance-update/) had not started live tests in November 2026.
- [Coinbase was blocked](https://cointelegraph.com/news/philippines-blocks-coinbase-gemini-unlicensed-vasps) in December 2025.
- No personal interface was found for PDAX, GCrypto or Maya.

Apple's review rules 3.1.5 and 5.1.1 ask for a license and a company for apps that trade crypto, so none of this is in the iPhone app.

## Not tried

No real account, key or order was used, and none of these hosts was called: all tests use stand-ins built from the documents. The signatures are checked against the examples Binance and Kraken publish.
Try the Binance test network first. Least certain are the names of permissions at Coins.ph and OKX, and the link to Jupiter's own page. A permission Heron does not know refuses the key.
