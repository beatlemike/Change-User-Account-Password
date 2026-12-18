<img src="Jamf%20MDM%20Password%20Reset%20Icon.png" alt="Jamf MDM Password Reset" width="128">

# Change User Account Scripts
![platform][platform-Jamf-shield] ![language][language-zshell-shield]

macOS scripts for managing and auditing local accounts on Jamf Pro–managed Mac computers.

⚠️ **Base64 is encoding, not encryption. Handle parameters and logs accordingly.**

---

## Script Overview

| Script | Uses Script Parameters | Runs On | Uses Jamf API | Changes Local Accounts | Writes EA | swiftDialog UI | Safely Fail |
|------|------------------------|---------|---------------|------------------------|-----------|----------------|-------------|
| [Change User Account Password](Change%20User%20Account%20Password.zsh) | ✅ | Each Mac computer | ❌ | ✅ | ❌ | ❌ | ✅ |
| [Jamf Local Admin Audit](Jamf%20Local%20Admin%20Audit.zsh) | ✅ | Admin's Mac computer | ✅ | ❌ | ✅ | ✅ | ✅ |
| [Jamf MDM Password Reset](Jamf%20MDM%20Password%20Reset.zsh) | ✅ | Admin's Mac computer | ✅ | ✅ | ❌ | ✅ | ✅ |

---

## Table of Contents

- [Change User Account Password](#change-user-account-password)
  - [What It Does](#what-it-does)
  - [How It Works](#how-it-works)
  - [Usage](#usage)
  - [Exit Codes](#exit-codes)
- [Jamf Local Admin Audit](#jamf-local-admin-audit)
  - [What It Does](#what-it-does-1)
  - [How It Works](#how-it-works-1)
  - [Usage](#usage-1)
  - [Requirements](#requirements)
- [Jamf MDM Password Reset](#jamf-mdm-password-reset)
  - [What It Does](#what-it-does-2)
  - [How It Works](#how-it-works-2)
  - [Usage](#usage-2)
  - [Requirements](#requirements-1)
- [Notes for Developers](#notes-for-developers)

---

# Change User Account Password

Changes a local user's password **only if** a provided old password successfully authenticates first. Built for workflows where credentials are passed in **base64**.

## What It Does

- Accepts a **username** and **old/new passwords** via script parameters
- Decodes passwords from **base64** at runtime
- Confirms the user exists locally, and exits cleanly with no changes if it doesn't
- Skips the change entirely if the **new password already works**
- Accepts **multiple old passwords** (comma-separated) and uses the first one that authenticates
- Changes the password only when an old password verifies
- Logs each step to terminal and to `~/Library/Logs/ORG/Change User Account Password <date>.log` (`/Library/Logs/ORG` if no one is logged in)
- Exits **non-zero** on any failure so Jamf reports the policy as failed

## How It Works

1. Check Script Parameters
   - Exits `1` if the account or either password parameter is blank

2. Check for User Existence
     ```
     dscl . -read /Users/<username>
     ```
   - If the account isn't on the Mac computer, logs a warning and exits `0` with no changes

3. Decode New Password
     ```
     base64 --decode
     ```

4. Check if New Password Is Already Set
     ```
     dscl . auth <username> "<newPassword>"
     ```
   - If it authenticates, no change is needed and the script exits `0`

5. Try Old Password(s)
   - Splits Parameter 5 on commas, decodes each one, and tries them in order
     ```
     dscl . auth <username> "<oldPassword>"
     ```
   - Stops at the first match. If none work, exits `1`

6. Change Password
     ```
     dscl . -passwd /Users/<username> "<oldPassword>" "<newPassword>"
     ```
   - Logs the exit code and exits `1` on failure

## Usage

Intended to be run via a Jamf Pro policy:

| Parameter | Value |
|-----------|-------|
| 4 | Local account to update |
| 5 | Old password(s), base64. Multiple: encode **each** password separately, then comma-separate (`b2xkMQ==,b2xkMg==`) |
| 6 | New password, base64 |

- Works with local accounts managed by `dscl`

## Exit Codes

| Code | Meaning |
|------|---------|
| 0 | Password changed, already set, or account not on this Mac computer |
| 1 | Missing parameters, decode failed, no old password verified, or change failed |

---

# Jamf Local Admin Audit

Audits which Mac computers have a local admin account (default `localadmin`) that Jamf's **SetAutoAdminPassword** MDM command can actually reset. Reads the **Jamf Pro API only**, nothing is checked on the computers themselves. Results are written to a Jamf **Extension Attribute** so they show in inventory and can drive smart groups. Companion to [Jamf MDM Password Reset](#jamf-mdm-password-reset).

## What It Does

- Prompts for Jamf credentials with swiftDialog, with an optional **Test Mode** that skips EA writes
- Audits a single computer, a smart group, a static group, or **all computers**
- For each computer, checks Jamf's LAPS account list for the target account created by MDM (DEP/Setup Assistant)
- Writes one of these statuses to the EA:

| Status | Meaning |
|--------|---------|
| `Managed` | Account exists and was created by MDM, so SetAutoAdminPassword can reset it |
| `Not Managed` | Account exists locally but wasn't created by MDM |
| `No <account>` | Account isn't on the computer |

- Shows a progress window while running and a summary table when done
- Logs each step to terminal and to `~/Library/Logs/ORG/Local Admin Audit <date>.log`

## How It Works

1. Check Parameters
   - Exits `1` if the Jamf Pro URL or Extension Attribute ID is blank

2. Collect Credentials
   - swiftDialog prompts for Jamf username, password, and Test Mode. Cancel exits `0`

3. Authenticate
     ```
     POST /api/v1/auth/token
     ```
   - Token refreshes automatically every 15 minutes and is invalidated on exit, including Ctrl-C

4. Build the Target List
   - **Single:** `GET /api/v4/computers-inventory?filter=general.managementId==...`
   - **Smart Group:** `GET /api/v3/computer-groups/smart-group-membership/<id>`
   - **Static Group:** `GET /JSSResource/computergroups/id/<id>`
   - **All Computers:** pages through `GET /api/v4/computers-inventory` 100 at a time
   - Group names are resolved to IDs automatically, or you can pass the ID

5. Check Each Computer
     ```
     GET /api/v2/local-admin-password/<managementId>/accounts
     ```
   - Looks for the target account with `userSource == "MDM"`
   - Falls back to the inventory's local user accounts to tell `Not Managed` from `No <account>`

6. Write the Result
     ```
     PATCH /api/v4/computers-inventory-detail/<id>
     ```

### Failure Handling

| Situation | Result |
|-----------|--------|
| LAPS lookup returns 401/403 | Run **stops**, nothing more is written, exits `1` |
| LAPS lookup fails any other way | Counted as **Lookup Failed**, EA left unchanged |
| EA write fails | Counted as **Write Failed**, HTTP code logged |
| Bad credentials, group not found, or computer not found | Exits `1` |
| Ctrl-C or terminated | Token invalidated, temp files removed, exits `130` |

## Usage

Intended to be run via a Jamf Pro **Self Service** policy on an admin's Mac computer:

| Parameter | Value | Default |
|-----------|-------|---------|
| 4 | Jamf Pro URL | *required* |
| 5 | Organization name | `ORG` |
| 6 | Banner color hex (no `#`) | `000080` |
| 7 | Path to logo image | *blank* |
| 8 | Local account to audit | `localadmin` |
| 9 | Extension Attribute ID | *required* |
| 10 | Target (see below) | *blank* |

**Target (Parameter 10):**

| Value | Audits |
|-------|--------|
| *blank* | All computers |
| `<managementId>` | One computer |
| `sg:<name or ID>` | Smart group members |
| `stg:<name or ID>` | Static group members |

- Use `-` in Parameters 5–8 or 10 to fall back to the default

## Requirements

- swiftDialog installed at `/usr/local/bin/dialog`
- `jq` (built into macOS 15+)
- A computer Extension Attribute (text field, or pop-up menu with the three status values)
- Jamf account privileges to read computers, update computers, read smart/static computer groups, and view local admin password (LAPS) accounts

---

# Jamf MDM Password Reset

Resets a local admin account's password by sending Jamf's **SET_AUTO_ADMIN_PASSWORD** MDM command through the Jamf Pro API. Only targets computers where the account was created by MDM, since that's the only kind the command can reset. Use [Jamf Local Admin Audit](#jamf-local-admin-audit) first to see where it will work.

## What It Does

- Prompts with swiftDialog for the **admin account**, a **new password** (entered twice), and Jamf credentials
- Targets a single computer, a smart group, a static group, or **all computers**
- Looks up the account's GUID in Jamf's LAPS account list and **skips** any computer without an MDM-created account
- Sends the reset command to each matching computer
- Shows a progress window with Sent/Failed counts and a summary table when done
- Logs each step to terminal and to `~/Library/Logs/ORG/Jamf MDM Password Reset <date>.log`
- Never logs the new password

## How It Works

1. Check Parameters
   - Exits `1` if the Jamf Pro URL is blank

2. Collect Account and Password
   - swiftDialog prompts for the admin username, new password, and confirmation
   - Exits `1` if anything is blank or the passwords don't match. Cancel exits `0`

3. Collect Credentials
   - swiftDialog prompts for Jamf username and password. Cancel exits `0`

4. Authenticate
     ```
     POST /api/v1/auth/token
     ```
   - After 15 minutes, tries `POST /api/v1/auth/keep-alive` first, then re-authenticates if that fails
   - Token is invalidated on exit, including Ctrl-C

5. Build the Target List
   - **Single:** `GET /api/v4/computers-inventory?filter=general.managementId==...`
   - **Smart Group:** `GET /api/v3/computer-groups/smart-group-membership/<id>`
   - **Static Group:** `GET /JSSResource/computergroups/id/<id>`
   - **All Computers:** pages through `GET /api/v4/computers-inventory` 100 at a time
   - For each computer, finds the account GUID with `userSource == "MDM"`:
     ```
     GET /api/v2/local-admin-password/<managementId>/accounts
     ```
   - If no computers match, shows a "none found" dialog and exits `0`

6. Send the Command
     ```
     POST /api/v2/mdm/commands
     ```
   - `commandType: SET_AUTO_ADMIN_PASSWORD` with the account GUID and new password
   - HTTP `200`/`201` counts as **Sent**, anything else as **Failed**

### Failure Handling

| Situation | Result |
|-----------|--------|
| Computer has no MDM-created account | **Skipped** |
| Command rejected by Jamf | Counted as **Failed**, HTTP code logged |
| Bad credentials, group not found, or re-authentication fails | Exits `1` |
| Ctrl-C or terminated | Token invalidated, temp files removed, exits `130` |

## Usage

Intended to be run via a Jamf Pro **Self Service** policy on an admin's Mac computer:

| Parameter | Value | Default |
|-----------|-------|---------|
| 4 | Jamf Pro URL | *required* |
| 5 | Organization name | `ORG` |
| 6 | Banner color hex (no `#`) | `000080` |
| 7 | Path to logo image | *blank* |
| 8 | Target (see below) | *blank* |

**Target (Parameter 8):**

| Value | Resets |
|-------|--------|
| *blank* | All computers |
| `<managementId>` | One computer |
| `sg:<name or ID>` | Smart group members |
| `stg:<name or ID>` | Static group members |

- Use `-` in Parameters 5–8 to fall back to the default

## Requirements

- swiftDialog installed at `/usr/local/bin/dialog`
- `jq` (built into macOS 15+)
- Target account created by MDM (DEP/Setup Assistant), not by the jamf binary
- Jamf account privileges to read computers, read smart/static computer groups, view local admin password (LAPS) accounts, and send computer remote commands

---

## Notes for Developers

- Base64 is **not** encryption. Avoid logging decoded passwords and be mindful of things like Jamf policy logs.
- **Change User Account Password** encodes each old password individually before comma-separating. Encoding the whole list as one string won't work.
- **Jamf Local Admin Audit** never touches the endpoints. A `Managed` result means Jamf has the account on record, run inventory first if a Mac computer's local accounts may be stale.
- Run the audit in **Test Mode** first to confirm results before writing EAs fleet-wide.
- **Jamf MDM Password Reset** builds the command JSON with `jq`, so passwords with quotes or backslashes are safe.
- A **Sent** result only means Jamf queued the command. The computer still has to check in and acknowledge it.
- All three scripts are built on the macOS Script Template (`logMe`/`logSuccess`/`logWarn`/`logError`/`exitScript`).

<!-- LINKS AND IMAGES -->
[platform-Jamf-shield]: https://img.shields.io/badge/platform-Jamf-blue
[language-zshell-shield]: https://img.shields.io/badge/language-zshell-green
