# Release Kit v1 — Anna's Diary

**Candidate only · NOT STORE READY · zero verified PASS.**

Factory baseline: `riccardopinato/App-Factory-Core@24971bfc4913d4d9be399c138185fb089e30c970` (Golden Index v32). This repo declaration is based on source `8838391fca9e8592a8c7e51c884a8be389936502`, not a validated production build.

## Project-specific source inputs
- `AGENTS.md`
- `docs/PRODUCT_BIBLE.md`
- `docs/PLAY_STORE_DATA_SAFETY.md`
- `docs/V100_E_DISTRIBUTION_STORE_READINESS.md`

## Scope and evidence boundary
Account/cloud sync and RevenueCat present; physical QA, Google OAuth/deletion, billing and signed Play distribution are NOT verified. Public URLs remain unverified; inspect merged manifest/permissions and deployed destinations.

The 14 gate states are provisional declarations, not certification. A conditional NOT_APPLICABLE requires source/SDK/merged-manifest confirmation for the exact release. All ten common gates remain NOT_VERIFIED. Links are null rather than fabricated URLs. Repository-relative documents are evidence pointers, not legal/Store attestation. No user data, app implementation, build, signing, distribution or Play settings were changed.

Validate with the canonical Factory Core script: `python3 /path/to/App-Factory-Core/release-kit/v1/check_manifest.py release-kit/manifest.json`. Expected: structural validity and NOT READY. Before Store promotion recheck merged permissions/SDKs, public privacy/support/deletion destinations, physical behavior, exact signed artifact, Data Safety and Play Console.

## In-app privacy source mapping — 09/12/2026

La schermata Privacy Center in `lib/src/screens/backup_settings.dart` contiene già un collegamento HTTPS alla pagina privacy GitHub Pages; il Release Kit registra ora il **puntatore verificato al file sorgente**. Il gate `privacy_in_app` resta NOT_VERIFIED: la URL pubblica deve essere verificata live, la navigazione su device collaudata e i dati/finalità approvati. Conservati `links.privacy_policy=null` e `account_deletion=null` fino a verifica esterna del portale.

La cancellazione remota è già implementata in `lib/src/screens/cloud_account.dart` ed esiste `legal/delete-account.html`, ma devono passare OAuth redirect, backend erasure e prova fisica. Il PDF richiede anche dichiarazione Health (Period Tracking e Activity/Fitness) per la release corrente; non fare certificazioni per inferenza.
