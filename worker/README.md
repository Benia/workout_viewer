# Runkee Worker

Weather proxy and the closed-test tester gift. Deployed by `.github/workflows/worker.yml`
on every push that touches `worker/`.

## Play Integrity (optional, raises the bar for the tester gift)

Without this the tester gift works exactly as before: Google sign-in + the e-mail list.
With it, the Worker also asks Google "is this request coming from a genuine, untampered
Play copy, running on a device that meets Play's integrity bar?" before handing out the
token. A Google outage or a missing/invalid key never *blocks* the gift (`checkIntegrity`
returns `null`, which is treated as "skip") -- it only adds protection once it works.

### One-time setup (Play Console + Google Cloud)

1. Play Console → your app → **Setup → API access**. If no Cloud project is linked yet,
   link one (or let Play Console create one for you).
2. On the linked Google Cloud project: **APIs & Services → Library**, enable
   **Play Integrity API**.
3. **IAM & Admin → Service Accounts → Create service account** (any name, e.g.
   `runkee-integrity`). No roles need to be granted in Cloud IAM itself.
4. Back in Play Console → **API access**, find that service account in the list and
   grant it the **View app information** permission (that is what lets it call Play
   Integrity for this app's package).
5. On the service account in Cloud Console: **Keys → Add key → Create new key → JSON**.
   Downloads a `.json` file -- this is a secret, never commit it or paste it into chat.
6. Add its *entire file content* as a GitHub secret named `PLAY_INTEGRITY_SA` on this
   repo (Settings → Secrets and variables → Actions). Next push to `worker/` (or a manual
   run of the "Deploy Runkee Worker" workflow) picks it up.

Nothing else to do on the app side -- `lib/services/premium.dart` and
`android/.../MainActivity.kt` already request and send the integrity token; the Worker
only *enforces* the check once the secret above exists.

## Subscription verification (optional, same secret)

Checks a purchase token against Google's own record (Android Publisher API,
`purchases.subscriptionsv2.get`) instead of trusting only what the phone itself reports.
Reuses the `PLAY_INTEGRITY_SA` service account from above -- one extra grant is needed:

7. Play Console → **API access** → find the same service account → grant it the
   **View financial data** permission as well (in addition to "View app information").

Without this permission (or without the secret at all) `/subscription` answers
`503 not_configured` and the app simply keeps using its existing 35-day local grace
period -- nothing breaks, it just doesn't get the extra server-side check.
