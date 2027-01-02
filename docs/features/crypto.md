# Crypto

AI use runs on your own provider account. No credits are included.

The **Crypto** part of the **Bills** page shows what you have at exchanges and in wallets, tells you about
prices, and places trades you say yes to. It is on the Mac and in the browser on that computer. The iPhone
app does not have it: Apple asks such apps for a license in each country.

## Connecting an account

In the browser, connect and remove accounts on the **Plugins** page, under **Crypto accounts and wallets**. On the Mac, they are in **Settings › Connectors**. What is in them is on **Money**, which opens from the small card on Home.

**An exchange.** Make an API key in your account there and paste it with its secret. Switch on reading.
Switch on spot trading only if you want to trade from Heron. Heron asks the exchange what the key may do and
refuses one that can withdraw, move coins, borrow or trade futures. The key stays in your computer's password store.

| Exchange | Look | Trade |
|---|---|---|
| Coins.ph | Yes | Yes |
| Binance | Yes | Yes |
| Binance test network (worthless coins) | Yes | Yes |
| Kraken, Coinbase, OKX, Bybit | Yes | No |

The page says where each exchange stands in the Philippines. If one does not serve your location, Heron says so
and does not go around it. PDAX, GCrypto and Maya have no official way in for a personal account, so Heron can't connect them.

**A wallet, such as Phantom.** Paste its public address, the one you give to people who send you coins. Solana, Bitcoin,
Ethereum, Base, Arbitrum, Polygon and BNB Smart Chain work. Outside Solana, Heron sees the network's own coin and USDC or USDT,
and not USDT on Polygon or USDC on BNB Smart Chain. Other tokens are missing from the sum.

Never type a recovery phrase or private key anywhere. Heron refuses one and saves nothing.

Unknown tokens in a Solana wallet are counted and left out. Many are sent to strangers as bait.

## Alerts

Add a price alert, such as BTC above 70,000 US dollars. Heron checks about every five minutes while it runs and tells you once.
**Tell me when an amount changes** looks at your accounts about every 15 minutes.

## Asking about a coin

"How has SOL done this month?" gives changes, highs and lows, swings and trading volume from daily prices at
Coins.ph or Kraken, and says so when the two disagree. This describes the past. Nobody knows what a price will do next,
and nothing here is financial advice.

## Trading

1. Start with practice money. It uses real prices and sends nothing. Real trades stay locked until you have made one practice trade.
2. Switch on **Allow real trades here** for an account. It is off at first.
3. Each trade shows the coin, the side, the amount, the fee and the most it can cost. Nothing is sent until you press the button.

An order is filled at once, within half a percent of the price you saw, or cancelled. If the exchange does not say what became of it,
Heron asks again and does not send it twice.

- **Limits:** 20 US dollars for one trade and 50 for 24 hours, until you change them. Buying and selling both count.
- **Stop all trading** stops everything at once. You can also tell Heron to stop in a conversation. Only the page starts it again.
- In a conversation, switch on **Let conversations use my crypto accounts** first. Every trade asks you, also in
  unrestricted mode, and "Always allow" is not offered.
- A conversation that holds a web page, a mail or another outside text can't place trades. Neither can your phone, a
  schedule, another agent or anything Heron starts by itself.

## Swaps on decentralized exchanges

Ask "Swap 1 SOL for USDC". Heron prepares it: what comes out, the price impact, slippage and network fee, and a link to open it in
Phantom or at Jupiter. You check and sign it in your own wallet. Jupiter looks for the best way over Raydium, Orca, Meteora and other Solana exchanges.

On Ethereum, Base, Arbitrum, Polygon and BNB Smart Chain Heron makes a Uniswap link for selling the network's own coin. Uniswap shows the cost there.
If your wallet asks for permission to spend a token, allow only the amount of this swap, never an unlimited one.
Heron warns about tokens nobody vouches for, look-alike names, tokens that are new or hard to sell, and a large price impact.
It can't catch every bad token.

## Removing an account

**Remove** deletes the account and its key from Heron. Delete the key at the exchange too. Crypto accounts do not move to another computer with a backup.
