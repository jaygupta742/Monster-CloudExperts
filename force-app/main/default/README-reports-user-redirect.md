# Reports user + "Open Reports & Dashboards" button

Two parts: a **read-only reports user**, and a **button** that signs approved users in as that user.

## What is in the repo

| Piece | Metadata |
|---|---|
| Reports-only access | `Reports_Viewer_Only` permission set (Run Reports, Export Reports, View Public Dashboards/Reports; no create/edit) |
| Who may use the button | `Reports_User_Redirect` custom permission, granted by `Reports_User_Redirect_Access` permission set |
| Settings | `Reports_User_Redirect_Config__mdt` record `Default` (ships inactive with placeholders) |
| Audit | `Reports_Redirect_Log__c` (one row per click: who, when, IP, status) |
| Logic | `ReportsUserRedirectController` (+ `ReportsUserRedirectControllerTest`) |
| UI | LWC `reportsUserRedirectButton` (Home page / App page) |

## One-time org setup (not in metadata)

1. **Reports user**: metadata is in the repo: profile `Reports Viewer` (Salesforce Platform licence, no API Enabled),
   permission set `Reports_Viewer_Only` (run/export reports, view dashboards) and `Reports_Viewer_Data_Access`
   (Read + View All on the ~37 objects the reports use, read-only custom fields; generated from the repo's reports,
   so add objects when new reports need them). Create a user on that profile with both permission sets
   (QA: `reports.viewer-wnmg@force.com.qa`, Prod: `reports.viewer-wnmg@force.com`; placeholder email, no welcome email;
   it never needs a password).
   The profile is explicitly locked down (a metadata-created profile otherwise inherits a template with API, Setup,
   Create/Customize Reports etc. switched on): only the `Reports_Viewer` Lightning app (Reports + Dashboards tabs),
   no Apex/Visualforce access, no Edit button anywhere (no Create/Customize Reports, folder access is Viewer only).
   **After the profile is first deployed to an org, run `python3 -I scripts/lock_down_reports_profile.py "<org>" --apply`.**
   The template differs per org and also grants create/edit/delete on ~27 standard objects, extra system permissions and
   extra standard tabs (Prod: 16, e.g. Event Monitoring, Shield). The script asks the org what the profile really grants
   and switches it off; run it without `--apply` to only look.
   **Folders**: add the user to public group `Reports_Viewers`, then share every report/dashboard folder with it as Viewer
   using `scripts/share_report_folders.py` (steps in the script header; run it on a retrieve from the TARGET org,
   not on the repo files; it also writes the deploy manifest). Reports in a user's *private* folder can't be shared; move them to a shared folder first.
   Standard-field access (e.g. Account Phone, Industry) is not granted: check Account/Contact report columns and add as needed.
2. **Certificate**: in Setup > Certificate and Key Management use an existing cert or create one. Download the public `.crt`.
   QA uses `SelfSignedCert_08Jun2026_070648` (expires 2027-06-08), Prod uses `SelfSignedCert_17Jun2026_064326`
   (expires 2027-06-17). Before expiry, upload the new `.crt` to the External Client App and change `Certificate_Name__c`.
3. **App for the JWT bearer flow**. Orgs that cannot create Connected Apps (QA is one) use an **External Client App**:
   - QA and Prod: `ReportsRedirectJwt` (Setup > External Client App Manager). Deployed from an mdapi folder, not from the
     repo, because it embeds that org's public certificate (`.crt`) and org id, and each org has different ones.
     Components: `ExternalClientApplication`, `ExtlClntAppGlobalOauthSettings` (certificate, `isNamedUserJwtEnabled=false`),
     `ExtlClntAppOauthSettings` (scopes `Web, RefreshToken`), `ExtlClntAppConfigurablePolicies`,
     `ExtlClntAppOauthConfigurablePolicies`. Use `sf project deploy start --metadata-dir`, without a test level.
   - Scopes: *Access the identity URL service (web)*, which is what lets the token be used with `frontdoor.jsp`, and
     *Perform requests at any time (refresh_token)*. In QA every JWT request was refused with "refresh_token scope is
     required and the connected app should be installed and preauthorized" until `RefreshToken` was added, even though the
     profile was already pre-authorized. A JWT sign-in never returns a refresh token, so this adds no access.
     Do not add `api`: the `Reports Viewer` profile has no API Enabled on purpose, so the user can't pull data via the API.
   - Leave `isNamedUserJwtEnabled` false: it makes Salesforce issue JWT-formatted access tokens. The bearer flow itself
     is enabled by uploading the certificate.
   - QA and Prod reuse an existing self-signed certificate whose private key is exportable, so anyone who can export that
     key can sign a request for the reports user. A dedicated certificate with a non-exportable key is safer.
   - Policies: *Permitted Users = Admin approved users are pre-authorized*, with the `Reports Viewer` profile listed
     (`commaSeparatedProfile`). IP Relaxation: Bypass, because the Apex server IP differs from the user's.
   - The consumer key is generated by Salesforce; retrieve `ExtlClntAppGlobalOauthSettings` to read it.
4. **Config**: Setup > Custom Metadata Types > Reports User Redirect Config > `Default`: set Target Username,
   Consumer Key, Certificate Name (developer name), Landing Path, then tick **Is Active**.
5. **Button users**: assign `Reports_User_Redirect_Access` to the individuals who may use it (Prod: only the admin
   `zubin.thomas-wnmg@force.com` so far, for testing). It also makes the
   **Open Reports** tab (App Launcher > All Items, page `Reports_Redirect_Page`) available to them. To show the button on
   the Home page instead, add the `reportsUserRedirectButton` component in App Builder.
6. **Auditors**: assign `Reports_Redirect_Audit` (read-only, View All on `Reports Redirect Log` and its fields; the object is
   Private and new fields have no field access until a permission set grants it) and build a report on it.

## Behaviour and limits to know about

- **Same-browser session clash**: the button opens a new tab, but Salesforce keeps one session cookie per My Domain per browser.
  After the new tab signs in as the reports user, the original tab is effectively the reports user too, and the original user must log in again.
  A web page cannot open an incognito window, so the card tells users to use the button from a private window to avoid this.
- **New-tab behaviour**: the component calls Apex first and then opens the returned URL with `window.open`. Lightning Locker's
  `SecureWindow.open` accepts only http:, https:, mailto: and relative URLs, so a blank tab cannot be pre-opened with
  `about:blank` (that call threw and surfaced as `Uncaught (in promise) [object Object]`). A browser that blocks a tab opened
  after the Apex call gets a normal "Open Reports & Dashboards" link on the card instead.
- **Shared-account attribution**: report views and exports appear under the reports user in Salesforce's own history.
  `Reports_Redirect_Log__c` records who started each session; it can't tell which report that person then exported.
- **Session IP lock**: if the reports user's profile has "Lock sessions to the IP address from which they originated",
  `frontdoor.jsp` will fail because the token is minted server-side. Relax that for this profile.
- **Troubleshooting**: Setup > Login History for the reports user. `Failed: Not approved for access` with application
  `Reports Redirect JWT` means the app is not pre-authorized for the profile (or a required scope is missing, see step 3).
- **Kill switch**: untick `Is_Active__c` on the config record to disable the feature instantly.
- **Rate limit**: `isRateLimited()` blocks a user after `Max_Requests_Per_Minute__c` Success or Failed attempts in a rolling minute (Blocked rows do not count). Set to 0 to disable.
