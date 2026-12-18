#!/bin/zsh --no-rcs

####################################################################################################
#
# Jamf MDM Password Reset Command
#
####################################################################################################
#
# Description
#
#   Sends a SET_AUTO_ADMIN_PASSWORD MDM command via the Jamf Pro API to reset a local admin
#   account's password on a single computer, a smart group, a static group, or every computer.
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

jamf_url="${4:-""}"                 # Parameter 4: Jamf Pro URL
org_name="${5:-"ORG"}"              # Parameter 5: Organization name
banner_color="${6:-"000080"}"       # Parameter 6: Banner color hex (without #)
logo="${7:-""}"                     # Parameter 7: Path to logo image for swiftDialog
target="${8:-""}"                   # Parameter 8: Management ID, sg:, stg:, or blank

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Variable Types
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

jamf_user=""                        # from showCredsDialog
jamf_pass=""                        # from showCredsDialog
target_user=""                      # from showPasswordResetDialog
new_password=""                     # from showPasswordResetDialog
jamf_token=""                       # from getJamfToken
jamf_token_time=""                  # from getJamfToken

management_id=""                    # from parseTarget
smart_group=""                      # from parseTarget
static_group=""                     # from parseTarget
mode_label=""                       # from parseTarget

checked_count=0
sent_count=0
fail_count=0

dialog_bin="/usr/local/bin/dialog"
dialog_title="${org_name} MDM Password Reset"
dialog_command_file="/tmp/${org_name}_MDM_Command.log"
management_id_temp="/tmp/${org_name}_mdm_ids_$$.txt"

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
log_name="Jamf MDM Password Reset $(/bin/date "+%Y-%m-%d %H.%M.%S").log"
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
		logMe " ✅ ${org_name} MDM Password Reset Complete" "banner"
	else
		logMe " ❌ ${org_name} MDM Password Reset Failed ($1)" "banner"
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
	[[ "$target" == "-" ]] && target=""

	# Strip trailing slash and quotes
	jamf_url="${jamf_url%/}"
	logo="${logo#\"}"; logo="${logo%\"}"
}

# Makes sure the required parameters showed up
checkParameters() {
	[[ -z "$jamf_url" ]] && { logError "Missing Jamf Pro URL (Parameter 4)"; exitScript 1; }
}

# Works out if the target is a smart group, static group, single computer, or everything
parseTarget() {
	if [[ "$target" == sg:* ]]; then
		smart_group="${target#sg:}"; mode_label="Smart Group"
	elif [[ "$target" == stg:* ]]; then
		static_group="${target#stg:}"; mode_label="Static Group"
	elif [[ -n "$target" ]]; then
		management_id="$target"; mode_label="Single"
	else
		mode_label="Bulk"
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

# Keeps the token alive, or re-authenticates, if it's older than 15 minutes
refreshJamfTokenIfNeeded() {
	local now
	local elapsed
	local new_token

	now=$(/bin/date +%s)
	elapsed=$(( now - jamf_token_time ))
	[[ $elapsed -lt 900 ]] && return

	# Try keep-alive first
	logMe "Token age ${elapsed}s, attempting keep-alive..."
	new_token=$(/usr/bin/curl -s -X POST "${jamf_url}/api/v1/auth/keep-alive" \
		-H "Authorization: Bearer ${jamf_token}" | /usr/bin/jq -r '.token // empty')
	if [[ -n "$new_token" ]]; then
		jamf_token="$new_token"
		jamf_token_time=$now
		logSuccess "Keep-alive succeeded"
		return
	fi

	# Keep-alive flopped, log in again
	logWarn "Keep-alive failed, re-authenticating..."
	jamf_token=$(getJamfToken)
	if [[ $? -ne 0 || -z "$jamf_token" ]]; then
		logError "Re-authentication failed, aborting"
		exitScript 1
	fi
	jamf_token_time=$now
	logSuccess "Re-authentication succeeded"
}

# Looks up the account GUID in LAPS (only MDM sourced accounts work with SetAutoAdminPassword)
getLapsGuid() {
	/usr/bin/curl -s -X GET "${jamf_url}/api/v2/local-admin-password/${1}/accounts" \
		-H "Authorization: Bearer ${jamf_token}" -H "Accept: application/json" \
		| /usr/bin/jq -r --arg u "$target_user" '.results[]? | select(.username == $u and .userSource == "MDM") | .guid // empty'
}

# Looks up a computer's Management ID, account GUID, and name by Jamf ID
getComputerGuidPair() {
	local jamf_id="$1"
	local response
	local mid
	local guid=""
	local name

	response=$(/usr/bin/curl -s -X GET "${jamf_url}/api/v4/computers-inventory/${jamf_id}?section=GENERAL" \
		-H "Authorization: Bearer ${jamf_token}" -H "Accept: application/json")
	mid=$(echo "$response" | /usr/bin/jq -r '.general.managementId // empty')
	name=$(echo "$response" | /usr/bin/jq -r '.general.name // empty')
	[[ -n "$mid" ]] && guid=$(getLapsGuid "$mid")
	printf '%s\x1f%s\x1f%s\n' "$mid" "$guid" "$name"
}

# Looks up the account GUID and computer name for a single Management ID
getGuidForManagementID() {
	local mid="$1"
	local encoded
	local name
	local guid

	encoded=$(/usr/bin/jq -rn --arg v "general.managementId==\"${mid}\"" '$v|@uri')
	name=$(/usr/bin/curl -s -X GET "${jamf_url}/api/v4/computers-inventory?filter=${encoded}&section=GENERAL" \
		-H "Authorization: Bearer ${jamf_token}" -H "Accept: application/json" \
		| /usr/bin/jq -r '.results[0].general.name // empty')
	guid=$(getLapsGuid "$mid")
	printf '%s\x1f%s\n' "$guid" "$name"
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

# Sends the password reset command to one Management ID + GUID
sendMDMCommand() {
	local mid="$1"
	local guid="$2"
	local payload

	# Build the JSON with jq so odd characters in the password don't break it
	payload=$(/usr/bin/jq -n --arg mid "$mid" --arg guid "$guid" --arg pw "$new_password" \
		'{clientData: [{managementId: $mid, clientType: "COMPUTER"}], commandData: {commandType: "SET_AUTO_ADMIN_PASSWORD", guid: $guid, password: $pw}}')

	/usr/bin/curl -s -o /dev/null -w "%{http_code}" \
		-X POST "${jamf_url}/api/v2/mdm/commands" \
		-H "Authorization: Bearer ${jamf_token}" \
		-H "Content-Type: application/json" \
		--data-raw "$payload"
}

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Build Target List
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

# Checks a list of Jamf IDs and keeps the ones that have the target account
addGroupMembers() {
	local member_ids="$1"
	local member_count
	local jamf_id
	local pair
	local mid
	local guid
	local name

	member_count=$(echo "$member_ids" | /usr/bin/grep -c . | /usr/bin/tr -d ' ')
	logMe "Group members: ${member_count}"
	logMe ""
	checked_count=$(( checked_count + member_count ))

	while IFS= read -r jamf_id; do
		[[ -z "$jamf_id" ]] && continue
		refreshJamfTokenIfNeeded
		pair=$(getComputerGuidPair "$jamf_id")
		IFS=$'\x1f' read -r mid guid name <<< "$pair"
		[[ -z "$name" ]] && name="$jamf_id"

		# Has the account? On the list. No account? Skip it.
		if [[ -n "$mid" && -n "$guid" ]]; then
			printf '%s\x1f%s\x1f%s\n' "$mid" "$guid" "$name" >> "$management_id_temp"
			logSuccess "  ${name} → matched ${target_user}"
		else
			logMe "  SKIP: ${name} has no ${target_user} account"
		fi
	done <<< "$member_ids"
}

# Checks every computer in inventory and keeps the ones that have the target account
addAllComputers() {
	local page=0
	local page_size=100
	local fetched=0
	local total_count
	local page_count
	local response_temp="/tmp/${org_name}_mdm_page_$$.json"
	local mid
	local name
	local guid

	logMe "Querying Jamf Pro inventory for computers with a ${target_user} account..."
	total_count=$(/usr/bin/curl -s -X GET \
		"${jamf_url}/api/v4/computers-inventory?section=GENERAL&page=0&page-size=1" \
		-H "Authorization: Bearer ${jamf_token}" -H "Accept: application/json" | /usr/bin/jq -r '.totalCount // 0')
	logMe "Total computers in inventory: ${total_count}"

	while [[ $fetched -lt $total_count ]]; do
		# Grab one page of computers
		/usr/bin/curl -s -X GET \
			"${jamf_url}/api/v4/computers-inventory?section=GENERAL&page=${page}&page-size=${page_size}" \
			-H "Authorization: Bearer ${jamf_token}" -H "Accept: application/json" > "$response_temp"
		page_count=$(/usr/bin/jq -r '.results | length' "$response_temp")
		[[ "$page_count" -eq 0 ]] && break

		# One LAPS lookup per computer, there's no fleet-wide endpoint
		while IFS=$'\x1f' read -r mid name; do
			[[ -z "$mid" ]] && continue
			refreshJamfTokenIfNeeded
			guid=$(getLapsGuid "$mid")
			[[ -n "$guid" ]] && printf '%s\x1f%s\x1f%s\n' "$mid" "$guid" "$name" >> "$management_id_temp"
		done < <(/usr/bin/jq -r '.results[] | "\(.general.managementId // "")\u001f\(.general.name // "")"' "$response_temp")

		# On to the next page
		fetched=$(( fetched + page_count ))
		[[ "$page_count" -lt "$page_size" ]] && break
		(( page++ ))
	done

	checked_count=$(( checked_count + fetched ))
	/bin/rm -f "$response_temp"
}

# Removes temp files
cleanUp() {
	/bin/rm -f "$dialog_command_file" "$management_id_temp"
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

# Asks for Jamf credentials
showCredsDialog() {
	local dialog_result

	dialog_result=$(runAsUser "$dialog_bin" \
		--bannertitle "Jamf Credentials" \
		--bannerimage "color=#${banner_color}" \
		--textfield "Username,default=${logged_in_user}" \
		--textfield "Password,secure" \
		--button1text "Continue" --button2text "Cancel" \
		--width 350 --height 250 --moveable --json 2>/dev/null)

	# Cancel means quietly bow out
	if [[ $? -ne 0 ]]; then
		logWarn "Cancelled at credentials prompt"
		exitScript 0
	fi

	jamf_user=$(echo "$dialog_result" | /usr/bin/jq -r '.Username // empty')
	jamf_pass=$(echo "$dialog_result" | /usr/bin/jq -r '.Password // empty')

	# Need both to log in
	if [[ -z "$jamf_user" || -z "$jamf_pass" ]]; then
		logError "Missing credentials"
		exitScript 1
	fi
}

# Asks for the admin account to reset and its new password (twice)
showPasswordResetDialog() {
	local dialog_result
	local confirm_password

	dialog_result=$(runAsUser "$dialog_bin" \
		--bannertitle "$dialog_title" \
		--bannerimage "color=#${banner_color}" \
		--textfield "Admin Username" \
		--textfield "New Password,secure" \
		--textfield "Confirm Password,secure" \
		--button1text "Continue" --button2text "Cancel" \
		--width 350 --height 300 --moveable --json 2>/dev/null)

	# Cancel means quietly bow out
	if [[ $? -ne 0 ]]; then
		logWarn "Cancelled at password reset prompt"
		exitScript 0
	fi

	target_user=$(echo "$dialog_result" | /usr/bin/jq -r '."Admin Username" // empty')
	new_password=$(echo "$dialog_result" | /usr/bin/jq -r '."New Password" // empty')
	confirm_password=$(echo "$dialog_result" | /usr/bin/jq -r '."Confirm Password" // empty')

	# Need an account and a password
	if [[ -z "$target_user" || -z "$new_password" ]]; then
		logError "Missing target username or new password"
		exitScript 1
	fi

	# Fat fingers check
	if [[ "$new_password" != "$confirm_password" ]]; then
		logError "Password and confirmation do not match"
		exitScript 1
	fi
}

# Launches the swiftDialog progress window
showProgressDialog() {
	echo "progress: 0" > "$dialog_command_file"
	runAsUser "$dialog_bin" \
		--bannertitle "$dialog_title" --icon "$logo" \
		--bannerimage "color=#${banner_color}" \
		--width 600 --height 350 --progress 100 \
		--progresstext "Starting..." \
		--listitem "Sent" --listitem "Failed" \
		--button1text "Please Wait" --button1disabled \
		--moveable --commandfile "$dialog_command_file" &>/dev/null &
	/bin/sleep 2
}

# Updates the swiftDialog progress window
updateProgressDialog() {
	local progress_value="$1"
	local progress_text="$2"
	local sent="$3"
	local failed="$4"

	{
		echo "progress: ${progress_value}"
		echo "progresstext: ${progress_text}"
		echo "listitem: index: 0, status: wait, statustext: ${sent}"
		echo "listitem: index: 1, status: fail, statustext: ${failed}"
		echo ""
	} >> "$dialog_command_file"
}

# Shows a result dialog with a message and icon
showResultDialog() {
	local message="$1"
	local icon="$2"

	runAsUser "$dialog_bin" \
		--bannertitle "$dialog_title" --icon "$icon" \
		--bannerimage "color=#${banner_color}" \
		--message "$message" --button1text "OK" \
		--width 550 --height 450 --moveable &>/dev/null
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
dialog_title="${org_name} MDM Password Reset"
dialog_command_file="/tmp/${org_name}_MDM_Command.log"
management_id_temp="/tmp/${org_name}_mdm_ids_$$.txt"

logMe "================================================================" "banner"
logMe " ${org_name} MDM Password Reset" "banner"
logMe "================================================================" "banner"
logMe ""

logSuccess "Logged in user: $logged_in_user"
logSuccess "User home: $user_home"
logMe ""

# Make sure we have what we need, then figure out who we're resetting
checkParameters
parseTarget

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Collect Account and Credentials
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

# Ask which account to reset and what the new password should be
showPasswordResetDialog
logSuccess "Target account: ${target_user}"

# Ask for the Jamf login
showCredsDialog
logSuccess "Credentials collected for user: ${jamf_user}"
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
# Build Target List
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

# Start with an empty list of computers
: > "$management_id_temp"

logMe "----------------------------------------------------------------" "banner"

# Single computer
if [[ -n "$management_id" ]]; then
	logMe " Single Computer" "banner"
	logMe " Target: ${target_user}" "banner"
	logMe "----------------------------------------------------------------" "banner"
	logMe ""

	checked_count=1
	guid_pair=$(getGuidForManagementID "$management_id")
	IFS=$'\x1f' read -r guid computer_name <<< "$guid_pair"
	[[ -z "$computer_name" ]] && computer_name="$management_id"

	# Has the account? On the list. No account? Skip it.
	if [[ -n "$guid" ]]; then
		printf '%s\x1f%s\x1f%s\n' "$management_id" "$guid" "$computer_name" >> "$management_id_temp"
		logSuccess "  ${computer_name} → matched ${target_user}"
	else
		logMe "  SKIP: ${computer_name} has no ${target_user} account"
	fi

# Smart group
elif [[ -n "$smart_group" ]]; then
	logMe " ${smart_group}" "banner"
	logMe " Target: ${target_user}" "banner"
	logMe "----------------------------------------------------------------" "banner"
	logMe ""

	group_id=$(getSmartGroupID "$smart_group")
	if [[ -z "$group_id" ]]; then
		logError "Smart group not found: ${smart_group}"
		exitScript 1
	fi
	logMe "Smart group ID: ${group_id}"
	addGroupMembers "$(getSmartGroupMemberIDs "$group_id")"

# Static group
elif [[ -n "$static_group" ]]; then
	logMe " ${static_group}" "banner"
	logMe " Target: ${target_user}" "banner"
	logMe "----------------------------------------------------------------" "banner"
	logMe ""

	group_id=$(getStaticGroupID "$static_group")
	if [[ -z "$group_id" ]]; then
		logError "Static group not found: ${static_group}"
		exitScript 1
	fi
	logMe "Static group ID: ${group_id}"
	addGroupMembers "$(getStaticGroupMemberIDs "$group_id")"

# All computers
else
	logMe " All Computers" "banner"
	logMe " Target: ${target_user}" "banner"
	logMe "----------------------------------------------------------------" "banner"
	logMe ""
	addAllComputers
fi

# No duplicates
/usr/bin/sort -u "$management_id_temp" -o "$management_id_temp"

# Count how many made the list
total_devices=$(/usr/bin/grep -c . "$management_id_temp" 2>/dev/null | /usr/bin/tr -d ' ')
[[ -z "$total_devices" ]] && total_devices=0

# Nobody had the account, so we're done
if [[ "$total_devices" -eq 0 ]]; then
	logWarn "No computers with a ${target_user} account found"
	showResultDialog "ℹ️ **No computers with a ${target_user} account found.**" "SF=magnifyingglass,color=gray"
	exitScript 0
fi

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Send MDM Commands
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

logMe ""
logMe "----------------------------------------------------------------" "banner"
logMe " Resetting ${target_user} password on ${total_devices} computers" "banner"
logMe "----------------------------------------------------------------" "banner"
logMe ""

# Show the progress window
showProgressDialog
updateProgressDialog 0 "Ready, resetting ${target_user} on ${total_devices} computers..." 0 0

# One computer at a time, send the reset
while IFS=$'\x1f' read -r mid guid computer_name; do
	[[ -z "$mid" ]] && continue

	# Fresh token if ours is getting old
	refreshJamfTokenIfNeeded

	# Send it and see if Jamf took it
	http_code=$(sendMDMCommand "$mid" "$guid")
	if [[ "$http_code" == "200" || "$http_code" == "201" ]]; then
		(( sent_count++ ))
		logSuccess "  Password reset sent to ${computer_name}"
	else
		(( fail_count++ ))
		logError "  Password reset not sent to ${computer_name} (HTTP ${http_code})"
	fi

	# Move the progress bar along
	processed=$(( sent_count + fail_count ))
	progress_pct=$(( (processed * 100) / total_devices ))
	updateProgressDialog "$progress_pct" "Processed ${processed} of ${total_devices}..." "$sent_count" "$fail_count"
done < "$management_id_temp"

# Close the progress window
updateProgressDialog 100 "Complete!" "$sent_count" "$fail_count"
/bin/sleep 1
echo "quit:" >> "$dialog_command_file"
/bin/sleep 1

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Summary
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

skipped_count=$(( checked_count - sent_count - fail_count ))

logMe ""
logMe "----------------------------------------------------------------" "banner"
logMe " ${mode_label} ${target_user} Password Reset Results" "banner"
logMe "----------------------------------------------------------------" "banner"
logMe " Checked: ${checked_count}" "banner"
logMe " Sent:    ${sent_count}" "banner"
logMe " Failed:  ${fail_count}" "banner"
logMe " Skipped: ${skipped_count}" "banner"

# Same summary, but in a popup
showResultDialog \
	"**${mode_label} ${target_user} Password Reset Complete**\n\n| Result | Count |\n|:---|---:|\n| 🔍 Checked | **${checked_count}** |\n| ✅ Sent | **${sent_count}** |\n| ❌ Failed | **${fail_count}** |\n| ⏭️ Skipped | **${skipped_count}** |" \
	"SF=checkmark.circle.fill,color=green"

####################################################################################################
#
# Exit
#
####################################################################################################

exitScript 0
