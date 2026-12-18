#!/bin/zsh --no-rcs

####################################################################################################
#
# Jamf Local Admin Account Audit
#
####################################################################################################
#
# Description
#
#   Reads the Jamf Pro API only, nothing is checked on the computers themselves. Checks whether
#   the target local account exists, and if it's the DEP/Setup-Assistant-created account so that
#   the SetAutoAdminPassword MDM can actually reset it. Writes the result into a Jamf Extension
#   Attribute so it's visible in inventory and usable in smart groups.
#
####################################################################################################
#
# HISTORY
#
#   Version 1.0.0, 12.17.2026, Mike Fredette (@beatlemike)
#
####################################################################################################

####################################################################################################
#
# Global Variables
#
####################################################################################################

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Jamf Parameters
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

jamf_url="${4:-""}"                 # Parameter 4:  Jamf Pro URL
org_name="${5:-"ORG"}"              # Parameter 5:  Organization name
banner_color="${6:-"000080"}"       # Parameter 6:  Banner color hex (without #)
logo="${7:-""}"                     # Parameter 7:  Path to logo image for swiftDialog
target_user="${8:-"localadmin"}"       # Parameter 8:  Local account being audited
ea_definition_id="${9:-""}"         # Parameter 9:  Extension Attribute ID
target="${10:-""}"                  # Parameter 10: Management ID, sg:, stg:, or blank

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Variable Types
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

export LC_ALL="en_US.UTF-8"         # Jamf needs UTF-8 for the swiftDialog emoji

jamf_user=""                        # from showCredsDialog
jamf_pass=""                        # from showCredsDialog
test_mode="false"                   # from showCredsDialog (true = doesn't write EA)
jamf_token=""                       # from getJamfToken
jamf_token_time=""                  # from getJamfToken

management_id=""                    # from parseTarget
smart_group=""                      # from parseTarget
static_group=""                     # from parseTarget

abort_run="false"                   # from auditComputer (true = Jamf denied LAPS lookup)
laps_guid=""                        # from getLapsGuid
laps_http_code=""                   # from getLapsGuid

checked_count=0
managed_count=0
not_managed_count=0
no_account_count=0
lookup_fail_count=0
fail_count=0

dialog_bin="/usr/local/bin/dialog"
dialog_title="${org_name} Local Admin Audit"
dialog_command_file="/tmp/${org_name}_Audit_Command.log"

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# User
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

# Get the logged in user, their UID, and their home folder
logged_in_user=$(/usr/bin/stat -f %Su /dev/console)
logged_in_uid=$(/usr/bin/id -u "$logged_in_user")
user_home=$(/usr/bin/dscl . -read "/Users/$logged_in_user" NFSHomeDirectory | /usr/bin/awk '{print $2}')

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Logging
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

# Use the user's Logs folder if someone's logged in, otherwise the system Logs folder
if [[ -z "$logged_in_user" || "$logged_in_user" == "root" || "$logged_in_user" == "loginwindow" ]]; then
	log_dir="/Library/Logs/ORG"
else
	log_dir="$user_home/Library/Logs/ORG"
fi
log_name="Local Admin Audit $(/bin/date "+%Y-%m-%d %H.%M.%S").log"
logfile="$log_dir/$log_name"

####################################################################################################
#
# Functions
#
####################################################################################################

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Logging
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

# Logs a timestamped message to terminal
logMe() {
	local msg="$1"
	local notimestamp="$2"

	if [[ -z "$msg" || -n "$notimestamp" ]]; then
		echo "$msg"
		[[ -n "$logfile" ]] && echo "$msg" >> "$logfile"
		return
	fi

	local ts
	ts=$(date "+%b %e %T")

	echo "$ts $msg"
	[[ -n "$logfile" ]] && echo "$ts $msg" >> "$logfile"
}

# Logs a success message
logSuccess() {
	logMe "✅ $1"
}

# Logs a warning message
logWarn() {
	logMe "⚠️ $1"
}

# Logs an error message
logError() {
	logMe "❌ $1"
}

# Logs the closing banner and exits with the given code
exitScript() {
	logMe ""
	logMe "================================================================" "banner"
	if [[ "$1" -eq 0 ]]; then
		logMe " ✅ ${org_name} Local Admin Audit Complete" "banner"
	else
		logMe " ❌ ${org_name} Local Admin Audit Failed ($1)" "banner"
	fi
	logMe "================================================================" "banner"

	exit "$1"
}

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Parameters
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

# Treats "-" as blank for optional parameters when run local, and tidies the rest
normalizeParameters() {
	[[ "$org_name" == "-" ]] && org_name="ORG"
	[[ "$banner_color" == "-" ]] && banner_color="000080"
	[[ "$logo" == "-" ]] && logo=""
	[[ "$target_user" == "-" ]] && target_user="localadmin"
	[[ "$target" == "-" ]] && target=""

	# Strip trailing slash and quotes
	jamf_url="${jamf_url%/}"
	logo="${logo#\"}"; logo="${logo%\"}"
}

# Makes sure the required parameters showed up
checkParameters() {
	[[ -z "$jamf_url" ]] && { logError "Missing Jamf Pro URL (Parameter 4)"; exitScript 1; }
	[[ -z "$ea_definition_id" ]] && { logError "Missing Extension Attribute ID (Parameter 9)"; exitScript 1; }
}

# Works out if the target is a smart group, static group, or single computer
parseTarget() {
	if [[ "$target" == sg:* ]]; then
		smart_group="${target#sg:}"
	elif [[ "$target" == stg:* ]]; then
		static_group="${target#stg:}"
	elif [[ -n "$target" ]]; then
		management_id="$target"
	fi
}

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Jamf API
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

# Gets a Jamf bearer token
getJamfToken() {
	local response
	local token

	response=$(/usr/bin/curl -s -X POST "${jamf_url}/api/v1/auth/token" \
		-H "Authorization: Basic $(printf '%s:%s' "${jamf_user}" "${jamf_pass}" | /usr/bin/base64)")
	token=$(echo "$response" | /usr/bin/jq -r '.token // empty')
	[[ -z "$token" ]] && return 1
	echo "$token"
}

# Kills the current bearer token, if we have one
invalidateJamfToken() {
	[[ -z "$jamf_token" ]] && return
	/usr/bin/curl -s -X POST "${jamf_url}/api/v1/auth/invalidate-token" \
		-H "Authorization: Bearer ${jamf_token}" > /dev/null
}

# Gets a new token if the current one is older than 15 minutes
refreshJamfTokenIfNeeded() {
	local now

	now=$(/bin/date +%s)
	[[ $(( now - jamf_token_time )) -lt 900 ]] && return

	jamf_token=$(getJamfToken)
	if [[ $? -ne 0 || -z "$jamf_token" ]]; then
		logError "Re-authentication failed, aborting"
		exitScript 1
	fi
	jamf_token_time=$now
	logSuccess "Re-authentication succeeded"
}

# Looks up the target account GUID in Jamf's LAPS account list (MDM sourced only)
getLapsGuid() {
	local mid="$1"
	local response
	local body

	laps_guid=""
	response=$(/usr/bin/curl -s -w "\n%{http_code}" -X GET "${jamf_url}/api/v2/local-admin-password/${mid}/accounts" \
		-H "Authorization: Bearer ${jamf_token}" -H "Accept: application/json")

	# Split the HTTP code off the end of the body
	laps_http_code="${response##*$'\n'}"
	body="${response%$'\n'*}"

	if [[ "$laps_http_code" == "200" ]]; then
		laps_guid=$(echo "$body" | /usr/bin/jq -r --arg u "$target_user" '.results[]? | select(.username == $u and .userSource == "MDM") | .guid // empty')
		return 0
	fi

	# 2 means permissions, 1 means anything else
	[[ "$laps_http_code" == "401" || "$laps_http_code" == "403" ]] && return 2
	return 1
}

# Writes the status into the computer's Extension Attribute
writeStatusToEA() {
	local jamf_id="$1"
	local acct_status="$2"
	local http_code

	http_code=$(/usr/bin/curl -s -o /dev/null -w "%{http_code}" -X PATCH "${jamf_url}/api/v4/computers-inventory-detail/${jamf_id}" \
		-H "Authorization: Bearer ${jamf_token}" -H "Content-Type: application/json" \
		-d "{\"extensionAttributes\":[{\"definitionId\":\"${ea_definition_id}\",\"values\":[\"${acct_status}\"]}]}")
	echo "$http_code"
}

# Resolves a smart group name to its ID, or passes the ID through
getSmartGroupID() {
	local name_or_id="$1"
	local encoded

	[[ "$name_or_id" =~ ^[0-9]+$ ]] && { echo "$name_or_id"; return; }
	encoded=$(/usr/bin/jq -rn --arg v "$name_or_id" '$v|@uri')
	/usr/bin/curl -s -X GET "${jamf_url}/api/v3/computer-groups/smart-groups?filter=name%3D%3D%22${encoded}%22" \
		-H "Authorization: Bearer ${jamf_token}" -H "Accept: application/json" \
		| /usr/bin/jq -r '.results[0].id // empty'
}

# Resolves a static group name to its ID, or passes the ID through
getStaticGroupID() {
	local name_or_id="$1"
	local encoded

	[[ "$name_or_id" =~ ^[0-9]+$ ]] && { echo "$name_or_id"; return; }
	encoded=$(/usr/bin/jq -rn --arg v "$name_or_id" '$v|@uri')
	/usr/bin/curl -s -X GET "${jamf_url}/JSSResource/computergroups/name/${encoded}" \
		-H "Authorization: Bearer ${jamf_token}" -H "Accept: application/json" \
		| /usr/bin/jq -r '.computer_group.id // empty'
}

# Lists Jamf computer IDs in a smart group
getSmartGroupMemberIDs() {
	/usr/bin/curl -s -X GET "${jamf_url}/api/v3/computer-groups/smart-group-membership/${1}" \
		-H "Authorization: Bearer ${jamf_token}" -H "Accept: application/json" \
		| /usr/bin/jq -r '.members[]'
}

# Lists Jamf computer IDs in a static group
getStaticGroupMemberIDs() {
	/usr/bin/curl -s -X GET "${jamf_url}/JSSResource/computergroups/id/${1}" \
		-H "Authorization: Bearer ${jamf_token}" -H "Accept: application/json" \
		| /usr/bin/jq -r '.computer_group.computers[].id'
}

# Looks up Jamf ID, Management ID, name, and whether the account exists locally
getComputerStatus() {
	/usr/bin/curl -s -X GET "$1" -H "Authorization: Bearer ${jamf_token}" -H "Accept: application/json" \
		| /usr/bin/jq -r --arg u "$target_user" '
			(.results[0] // .) |
			[
				(.id // ""),
				(.general.managementId // ""),
				(.general.name // ""),
				(([.localUserAccounts[]? | select(.username == $u) | .username] | first) // "")
			] | join("\u001f")
		'
}

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Audit
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

# Gets a computer's LAPS status, writes it to the EA, and tallies it for the log
auditComputer() {
	local jamf_id="$1"
	local mid="$2"
	local name="$3"
	local local_match="$4"
	local acct_status
	local write_code
	local laps_rc

	checked_count=$(( checked_count + 1 ))

	# Make sure the token is still good before asking Jamf
	refreshJamfTokenIfNeeded

	laps_guid=""
	if [[ -n "$mid" ]]; then
		getLapsGuid "$mid"
		laps_rc=$?

		# Permission error, flag it so the run stops
		if [[ $laps_rc -eq 2 ]]; then
			abort_run="true"
			return
		fi

		# Jamf never answered cleanly, leave the EA alone
		if [[ $laps_rc -ne 0 ]]; then
			lookup_fail_count=$(( lookup_fail_count + 1 ))
			logWarn "  ${name} → Lookup Failed, HTTP ${laps_http_code} (EA left unchanged)"
			return
		fi
	fi

	# Sort it into a bucket
	if [[ -n "$laps_guid" ]]; then
		acct_status="Managed"
		managed_count=$(( managed_count + 1 ))
	elif [[ -n "$local_match" ]]; then
		acct_status="Not Managed"
		not_managed_count=$(( not_managed_count + 1 ))
	else
		acct_status="No ${target_user}"
		no_account_count=$(( no_account_count + 1 ))
	fi

	# Test mode, log the result but skip the EA write
	if [[ "$test_mode" == "true" ]]; then
		logMe "  ${name} → ${acct_status} ℹ"
		return
	fi

	# Write it and see if Jamf liked it
	write_code=$(writeStatusToEA "$jamf_id" "$acct_status")
	if [[ "$write_code" == "200" || "$write_code" == "201" || "$write_code" == "204" ]]; then
		logMe "  ${name} → ${acct_status} ✔"
	else
		fail_count=$(( fail_count + 1 ))
		logMe "  ${name} → ${acct_status} ✖ (HTTP ${write_code})"
	fi
}

# Audits every computer in a smart or static group
auditGroupMembers() {
	local jamf_id
	local inputs
	local mid
	local name
	local local_match
	local progress_pct

	while IFS= read -r jamf_id; do
		[[ -z "$jamf_id" ]] && continue
		inputs=$(getComputerStatus "${jamf_url}/api/v4/computers-inventory/${jamf_id}?section=GENERAL&section=LOCAL_USER_ACCOUNTS")
		IFS=$'\x1f' read -r _ mid name local_match <<< "$inputs"
		auditComputer "$jamf_id" "$mid" "$name" "$local_match"
		[[ "$abort_run" == "true" ]] && break
		progress_pct=$(( (checked_count * 100) / total_targets ))
		updateProgressDialog "$progress_pct" "Checked ${checked_count} of ${total_targets}..."
	done <<< "$member_ids"
}

# Pages through every computer in inventory and audits each one (Proud of this)
auditAllComputers() {
	local page=0
	local page_size=100
	local fetched=0
	local total_count
	local page_count
	local response_temp="/tmp/${org_name}_audit_page_$$.json"
	local jamf_id
	local mid
	local name
	local local_match
	local progress_pct

	logMe "Querying Jamf Pro inventory for ${target_user} account status..."
	total_count=$(/usr/bin/curl -s -X GET \
		"${jamf_url}/api/v4/computers-inventory?section=GENERAL&page=0&page-size=1" \
		-H "Authorization: Bearer ${jamf_token}" -H "Accept: application/json" | /usr/bin/jq -r '.totalCount // 0')
	logMe "Total computers in inventory: ${total_count}"

	while [[ $fetched -lt $total_count ]]; do
		# Grab one page of computers
		/usr/bin/curl -s -X GET \
			"${jamf_url}/api/v4/computers-inventory?section=GENERAL&section=LOCAL_USER_ACCOUNTS&page=${page}&page-size=${page_size}" \
			-H "Authorization: Bearer ${jamf_token}" -H "Accept: application/json" > "$response_temp"
		page_count=$(/usr/bin/jq -r '.results | length' "$response_temp")
		[[ "$page_count" -eq 0 ]] && break

		# Audit everything on the page
		while IFS=$'\x1f' read -r jamf_id mid name local_match; do
			[[ -z "$jamf_id" ]] && continue
			auditComputer "$jamf_id" "$mid" "$name" "$local_match"
			[[ "$abort_run" == "true" ]] && break
			progress_pct=$(( (checked_count * 100) / total_count ))
			updateProgressDialog "$progress_pct" "Checked ${checked_count} of ${total_count}..."
		done < <(/usr/bin/jq -r --arg u "$target_user" '
			.results[] |
			[
				(.id // ""),
				(.general.managementId // ""),
				(.general.name // ""),
				(([.localUserAccounts[]? | select(.username == $u) | .username] | first) // "")
			] | join("\u001f")
		' "$response_temp")
		[[ "$abort_run" == "true" ]] && break

		# On to the next page
		fetched=$(( fetched + page_count ))
		[[ "$page_count" -lt "$page_size" ]] && break
		(( page++ ))
	done

	/bin/rm -f "$response_temp"
}

# Removes temp files
cleanUp() {
	/bin/rm -f "$dialog_command_file"
}

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# swiftDialog
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

# Runs a command as the logged in user
runAsUser() {
	if [[ "$EUID" -eq 0 ]]; then
		/bin/launchctl asuser "$logged_in_uid" sudo -u "$logged_in_user" "$@"
	else
		"$@"
	fi
}

# Asks for Jamf credentials and test mode
showCredsDialog() {
	local dialog_result

	dialog_result=$(runAsUser "$dialog_bin" \
		--bannertitle "Jamf Credentials" \
		--bannerimage "color=#${banner_color}" \
		--textfield "Username,default=${logged_in_user}" \
		--textfield "Password,secure" \
		--checkbox "Test Mode" \
		--button1text "Continue" --button2text "Cancel" \
		--width 350 --height 320 --moveable --json 2>/dev/null)

	# Cancel means quietly bow out
	if [[ $? -ne 0 ]]; then
		logWarn "Cancelled at credentials prompt"
		exitScript 0
	fi

	jamf_user=$(echo "$dialog_result" | /usr/bin/jq -r '.Username // empty')
	jamf_pass=$(echo "$dialog_result" | /usr/bin/jq -r '.Password // empty')

	# Test Mode checkbox, true means skip the EA writes
	[[ $(echo "$dialog_result" | /usr/bin/jq -r '."Test Mode"') == "true" ]] && test_mode="true"
}

# Launches the swiftDialog progress window
showProgressDialog() {
	echo "progress: 0" > "$dialog_command_file"
	runAsUser "$dialog_bin" \
		--bannertitle "$dialog_title" --icon "$logo" \
		--bannerimage "color=#${banner_color}" \
		--width 600 --height 200 --progress 100 \
		--progresstext "Starting..." \
		--button1text "Please Wait" --button1disabled \
		--moveable --commandfile "$dialog_command_file" &>/dev/null &
	/bin/sleep 2
}

# Updates the swiftDialog progress window
updateProgressDialog() {
	local progress_value="$1"
	local progress_text="$2"

	{ echo "progress: ${progress_value}"; echo "progresstext: ${progress_text}"; echo ""; } >> "$dialog_command_file"
}

# Shows a result dialog with a message and icon
showResultDialog() {
	local message="$1"
	local icon="$2"

	runAsUser "$dialog_bin" \
		--bannertitle "$dialog_title" --icon "$icon" \
		--bannerimage "color=#${banner_color}" \
		--message "$message" --button1text "OK" \
		--width 550 --height 480 --moveable &>/dev/null
}

####################################################################################################
#
# Do The Thing
#
####################################################################################################

# Make the log folder and hand it to the user if it's in their home
/bin/mkdir -p "$log_dir"
[[ "$log_dir" == "$user_home"* ]] && /usr/sbin/chown -R "$logged_in_user" "$log_dir"
logMe ""

# Log out of Jamf and clean up however we leave, and stop cleanly on Ctrl-C
trap 'invalidateJamfToken; cleanUp' EXIT
trap 'exitScript 130' INT TERM

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Begin Log
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

# Tidy up the parameters before they hit the banner
normalizeParameters
dialog_title="${org_name} Local Admin Audit"
dialog_command_file="/tmp/${org_name}_Audit_Command.log"

logMe "================================================================" "banner"
logMe " ${org_name} Local Admin Audit" "banner"
logMe "================================================================" "banner"
logMe ""

logSuccess "Logged in user: $logged_in_user"
logSuccess "User home: $user_home"
logMe ""

# Make sure we have what we need, then figure out what we're auditing
checkParameters
parseTarget

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Collect Jamf API Credentials
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

# Ask for the Jamf login
showCredsDialog

# Make sure we got a username and password
if [[ -z "$jamf_user" || -z "$jamf_pass" ]]; then
	logError "Missing credentials"
	exitScript 1
fi

logSuccess "Credentials collected for user: ${jamf_user}"
[[ "$test_mode" == "true" ]] && logWarn "TEST MODE, no EAs will be written"
logMe ""

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Authenticate with Jamf Pro
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

# Get a token so we can talk to Jamf
jamf_token=$(getJamfToken)
if [[ $? -ne 0 || -z "$jamf_token" ]]; then
	logError "Could not authenticate with Jamf Pro"
	exitScript 1
fi
jamf_token_time=$(/bin/date +%s)
logSuccess "Authenticated with Jamf Pro"
logMe ""

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Audit Target Scope
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

showProgressDialog

# Single computer
if [[ -n "$management_id" ]]; then
	logMe "----------------------------------------------------------------" "banner"
	logMe " Single Computer" "banner"
	logMe " Target: ${target_user}" "banner"
	logMe "----------------------------------------------------------------" "banner"
	logMe ""

	# Find the computer by Management ID
	encoded=$(/usr/bin/jq -rn --arg v "general.managementId==\"${management_id}\"" '$v|@uri')
	inputs=$(getComputerStatus "${jamf_url}/api/v4/computers-inventory?filter=${encoded}&section=GENERAL&section=LOCAL_USER_ACCOUNTS")
	IFS=$'\x1f' read -r jamf_id mid name local_match <<< "$inputs"
	if [[ -z "$jamf_id" ]]; then
		logError "Computer not found for Management ID ${management_id}"
		exitScript 1
	fi

	updateProgressDialog 0 "Checking ${name}..."
	auditComputer "$jamf_id" "$mid" "$name" "$local_match"
	updateProgressDialog 100 "Complete!"

# Smart group
elif [[ -n "$smart_group" ]]; then
	logMe "----------------------------------------------------------------" "banner"
	logMe " ${smart_group}" "banner"
	logMe " Target: ${target_user}" "banner"
	logMe "----------------------------------------------------------------" "banner"
	logMe ""

	# Find the group, then everyone in it
	group_id=$(getSmartGroupID "$smart_group")
	if [[ -z "$group_id" ]]; then
		logError "Smart group not found: ${smart_group}"
		exitScript 1
	fi
	member_ids=$(getSmartGroupMemberIDs "$group_id")
	total_targets=$(echo "$member_ids" | /usr/bin/grep -c . | /usr/bin/tr -d ' ')
	logMe "Smart group members: ${total_targets}"
	logMe ""
	auditGroupMembers

# Static group
elif [[ -n "$static_group" ]]; then
	logMe "----------------------------------------------------------------" "banner"
	logMe " ${static_group}" "banner"
	logMe " Target: ${target_user}" "banner"
	logMe "----------------------------------------------------------------" "banner"
	logMe ""

	# Find the group, then everyone in it
	group_id=$(getStaticGroupID "$static_group")
	if [[ -z "$group_id" ]]; then
		logError "Static group not found: ${static_group}"
		exitScript 1
	fi
	member_ids=$(getStaticGroupMemberIDs "$group_id")
	total_targets=$(echo "$member_ids" | /usr/bin/grep -c . | /usr/bin/tr -d ' ')
	logMe "Static group members: ${total_targets}"
	logMe ""
	auditGroupMembers

# All computers
else
	logMe "----------------------------------------------------------------" "banner"
	logMe " All Computers" "banner"
	logMe " Target: ${target_user}" "banner"
	logMe "----------------------------------------------------------------" "banner"
	logMe ""
	auditAllComputers
fi

# Close the progress window
echo "quit:" >> "$dialog_command_file"
/bin/sleep 1

# Stop here if Jamf denied the LAPS lookups
if [[ "$abort_run" == "true" ]]; then
	logError "Jamf denied the LAPS lookup (HTTP ${laps_http_code})"
	showResultDialog "**Audit stopped**\n\nJamf denied the LAPS lookup. Check the account used and its privileges, no EAs were changed." "SF=xmark.circle.fill,color=red"
	exitScript 1
fi

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Summary
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

logMe ""
logMe "----------------------------------------------------------------" "banner"
logMe " ${target_user} Audit Results" "banner"
logMe "----------------------------------------------------------------" "banner"
logMe " Checked:       ${checked_count}" "banner"
logMe " Managed:       ${managed_count}" "banner"
logMe " Not Managed:   ${not_managed_count}" "banner"
logMe " No Account:    ${no_account_count}" "banner"
logMe " Lookup Failed: ${lookup_fail_count}" "banner"
logMe " Write Failed:  ${fail_count}" "banner"

# Same summary, but in a popup
showResultDialog \
	"**${target_user} Audit Complete**\n\n| Result | Count |\n|:---|---:|\n| $(printf '\U0001F50D') Checked | **${checked_count}** |\n| ✅ Managed | **${managed_count}** |\n| ⚠️ Not Managed | **${not_managed_count}** |\n| ❌ No Account | **${no_account_count}** |\n| $(printf '\U0001F501') Lookup Failed | **${lookup_fail_count}** |\n| $(printf '\U0001F6D1') Write Failed | **${fail_count}** |" \
	"SF=checkmark.circle.fill,color=green"

####################################################################################################
#
# Exit
#
####################################################################################################

exitScript 0
