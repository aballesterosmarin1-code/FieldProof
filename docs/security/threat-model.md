# Threat model: identity, orgs and roles

Scope: sign-in, org membership, roles and access to orgs, sites and assets, as built by the end of week 2. Inspections, events, photos, reports and AI drafts are out of scope here and get their own section when they are built; until then their paths are closed by the deny-by-default rules. Who may do what is listed in the [role matrix](role-matrix.md).

## What we protect

| Asset | Why it matters |
|---|---|
| Org boundary | Orgs are separate companies (tenants). One org must never read or change another org's data, or learn that it exists. |
| Role claims (`org_id`, `role`) | They are the only input to every access decision. Whoever can set them controls the org. |
| Sites and assets | Client names and building lists are business data. Exact locations of client buildings are sensitive, so sites store only a coarse area label. |
| QR tokens | Scanning a label opens an asset. A guessable token would let anyone with the serial plate forge a label. |
| Inspection history (`lastInspectionAt`) | Must reflect approved inspections only; a client relies on it for compliance. |
| Accounts | Technicians share phones on site; a stolen session must not reach beyond its own org and role. |

## Trust boundaries

```mermaid
flowchart LR
    subgraph Untrusted
      M[Mobile app]
      C[Web console]
      X[Any HTTP client]
    end
    subgraph Firebase
      A[Firebase Auth<br/>signs ID tokens]
      R{{Security rules}}
      F[Cloud Functions<br/>Admin SDK]
      FS[(Firestore)]
    end
    M & C & X -->|password sign-in| A
    M & C & X -->|ID token| R --> FS
    M & C & X -->|ID token| F
    F -->|claims| A
    F -->|bypasses rules| FS
```

- **Everything on the client side is untrusted.** The apps hide areas by role, but a modified app or a plain HTTP client can send any request. Rules and callables decide; app navigation is UX only.
- **ID tokens are trusted** because Firebase Auth signs them. Their custom claims can only be written with the Admin SDK, which only runs in Cloud Functions (and, for the first admin of an org, a one-off operator script).
- **Cloud Functions bypass the rules**, so each callable re-checks the caller's claims itself.

## Threats and controls

STRIDE categories in brackets. "Test" points to the automated check that fails if the control breaks.

| # | Threat | Control | Test |
|---|---|---|---|
| T1 | A user of org B reads org A's org document, sites or assets by guessing paths. [I] | Every rule requires `token.org_id == orgId` from the path. | `role-matrix.test.ts` (other-org admin column), `org-access.test.ts`, `seed.test.ts` |
| T2 | A user lists `orgs` to discover other tenants. [I] | No `list` rule on `orgs`; only `get` on one's own org. | `role-matrix.test.ts` "List all orgs" |
| T3 | A technician raises their own role, or writes `org_id`/`role` into a document hoping rules read it. [E] | Rules read roles only from the token. Claims are set only by `setUserRole`, which requires an admin token. Nothing a client writes is used for authorization. | `org-access.test.ts` escalation cases, `functions/test/setUserRole.test.ts` |
| T4 | An admin of org B moves a user of org A into org B, or probes which UIDs exist in org A. [E, I] | `setUserRole` takes the org from the caller's token only (an `orgId` field is rejected) and answers `not-found` for users of another org, the same as for unknown UIDs. | `setUserRole.test.ts`, `npm run test:auth` |
| T5 | An admin demotes themself (or the last admin) and locks the org out. [D] | Admins cannot change their own role. Recovery of an org with no admin is an operator task. | `setUserRole.test.ts` |
| T6 | A forged or partial claim set (`role: "owner"`, `role` without `org_id`) is treated as some role. [E] | Rules and `readClaims` accept a claim set only if both claims are present and valid; otherwise nothing is granted, and the apps show "Waiting for access". | `org-access.test.ts` "role escalation and claim refresh", `role-matrix.test.ts` "no claims" column, core `session_test.dart` |
| T7 | A demoted or removed user keeps access with an old token. [E] | Tokens last at most one hour; the new role applies at the next refresh. **Accepted risk for now:** up to one hour of stale access. Revoking refresh tokens on demotion is planned with the hardening work (roadmap week 8). | `org-access.test.ts` claim refresh |
| T8 | A client viewer reads sites, assets, drafts or another client's reports. [I] | Client viewers get no site, asset, inspection, conflict, photo or draft access. They read only approved reports whose `clientId` (copied from the site at approval) equals their `client_id` claim, and a report's PDF only through that report's `pdfPath`. A missing or malformed `client_id` matches nothing; the claim grants nothing to other roles. | `role-matrix.test.ts` client_viewer column, `client-viewer.test.ts`, `seed.test.ts` |
| T9 | Precise building locations leak through site documents. [I] | Site documents accept only `name`, `areaLabel` and `clientId`; any coordinate field is refused. | `role-matrix.test.ts` "Store coordinates on a site" |
| T10 | Someone forges an asset label from the serial plate, or a label points at another org's site. [S, T] | `qrToken` is 22–64 random URL-safe characters, never equal to the serial; an asset's `siteId` must be an existing site of the same org. | `role-matrix.test.ts` QR and other-org site rows |
| T11 | A client back-dates or fakes `lastInspectionAt`. [T, R] | Only Cloud Functions write it; clients cannot create or change it. | `role-matrix.test.ts` "Set `lastInspectionAt`" |
| T12 | A new collection is added without rules and is open by default. [I, T] | Firestore and Storage rules end with a catch-all deny; every new path needs an explicit rule and a matrix row. | `role-matrix.test.ts` "Read or write any other path", `storage.test.ts` |
| T13 | Password guessing or credential stuffing against sign-in. [S] | Firebase Auth rate limits sign-in attempts. Unknown email, wrong password and invalid credentials all map to the same message ("Email or password is incorrect."), so sign-in does not reveal which emails exist. **Open:** App Check on callables (week 8) and an MFA option for admins. | `fieldproof_auth` `session_gate_test.dart` (error mapping) |
| T14 | Demo credentials or seed data reach a real project. [S, I] | Demo accounts and the seed only run against an emulator on a loopback address with project `demo-fieldproof`; the scripts refuse any other host. Demo emails use the reserved `.example` domain and all data is synthetic. | `npm run smoke:demo-users`, `npm run smoke:seed` in CI |
| T15 | Role changes cannot be traced afterwards. [R] | **Open:** `setUserRole` returns what changed but does not yet write an audit record. An append-only role-change log is planned with the users and roles console area. | — |
| T16 | A technician with a valid token skips the app and scripts raw Firestore REST calls: a self-chosen `receivedAt`, one forged write inside an atomic commit, NaN/±Infinity or huge numbers, other value types (maps, bytes, references), notes or signatures past their caps, field-mask PATCHes or DELETEs of events, writes to server-owned documents, or an unfiltered collection-group read of `events`. [T, I, D] | The rules judge every write on the stored result, whatever the client: `receivedAt` must equal `request.time`, a commit is refused as a whole if any write is refused, number answers must lie within ±1e9 (NaN and infinities fail both comparisons), text and signatures have length caps, events are create-only (an identical rewrite is the only allowed update), and every server-owned path is `write: if false`. | `tests/rules/direct-rest.test.ts` |

## Accepted risks and open items

- Up to one hour of stale access after a demotion (T7) until refresh-token revocation is added.
- No audit trail of role changes yet (T15).
- App Check enforcement exists for callables, Firestore and Storage but stays off in staging until the apps activate it ([staging runbook](../operations/staging.md#app-check)); until then any client with a valid token can call the callables and the REST API directly, which is why T16 is tested against raw requests.
- Bootstrapping the first admin of a real org is a manual operator step with the Admin SDK and is not yet scripted for staging.
- Mobile-specific threats (lost device, local cache encryption, OWASP Mobile Top 10) are reviewed when the offline cache and photo storage arrive (roadmap weeks 4 and 6).

## Reviewing this document

Update it, and the role matrix, in the same change as any new collection, callable, claim or role. The role matrix test fails if the Firestore table and the rules disagree.
