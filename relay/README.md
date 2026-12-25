# Tether relay

Lets your iPhone reach your Mac when they aren't on the same Wi-Fi. It runs on your own Cloudflare account.

The relay only passes bytes along. Your phone and Mac encrypt everything end to end and check each other's keys, so the relay (and Cloudflare) can see that they're talking, when, and how much, but not what they say.

## Set it up

You need [Node.js](https://nodejs.org) and a Cloudflare account.

```sh
cd relay
npm install
npx wrangler login           # opens your browser
npx wrangler deploy          # prints your address: https://tether-relay.<you>.workers.dev
npx wrangler secret put TOKEN   # recommended: choose a long random password
```

Without a password, any Mac that knows the address can use your relay (and your Cloudflare allowance). It still couldn't reach your Mac or phone.

Then, on your Mac: **Tether → Settings → Phones & Folders → Away from Home**. Paste the address and password, and click **Turn On**. Open Tether on your iPhone once while it's on the same Wi-Fi as your Mac, so it learns the address.

Your Mac has to be awake to be reached. New phones can only be paired at home.

## Work on it

```sh
npm run dev    # runs locally
npm test       # runs the real Worker locally and talks to it
```

How it works is described at the top of `src/index.ts`.
