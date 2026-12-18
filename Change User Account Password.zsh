#!/bin/zsh --no-rcs

####################################################################################################
#
# Change User Account Password
#
####################################################################################################
#
# Description
#
#   Changes a local account's password from a known old password to a new one. Old and new
#   passwords are passed in base64-encoded, and the old password can be a comma-separated list.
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

user_account="${4:-""}"     # Parameter 4: Local account to change
old_encoded_pw="${5:-""}"   # Parameter 5: Old password(s), base64, comma-separated
new_encoded_pw="${6:-""}"   # Parameter 6: New password, base64

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Variable Types
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

new_decoded_pw=""           # from decodeNewPassword
matched_old_pw=""           # from tryOldPasswords

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# User
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

# Get the logged in user and their home folder
logged_in_user=$(/usr/bin/stat -f %Su /dev/console)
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
log_name="Change User Account Password $(/bin/date "+%Y-%m-%d %H.%M.%S").log"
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
		logMe " ✅ ${user_account} Password Update Complete" "banner"
	else
		logMe " ❌ ${user_account} Password Update Failed ($1)" "banner"
	fi
	logMe "================================================================" "banner"

	exit "$1"
}

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Validation
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

# Makes sure Jamf handed us everything we need
checkParameters() {
	logMe "Checking parameters..."

	# No account, no point
	if [[ -z "$user_account" ]]; then
		logError "No user account provided (Parameter 4)"
		exitScript 1
	fi

	# Need both passwords to do anything
	if [[ -z "$old_encoded_pw" || -z "$new_encoded_pw" ]]; then
		logError "Old and/or new password not provided (Parameters 5/6)"
		exitScript 1
	fi

	logSuccess "Parameters loaded"
}

# Makes sure the account actually lives on this Mac, bails quietly if it doesn't
checkAccountExists() {
	logMe "Checking if ${user_account} exists..."

	# Nothing to change if the account isn't here
	if ! /usr/bin/dscl . -read "/Users/${user_account}" >/dev/null 2>&1; then
		logWarn "${user_account} is not on this Mac, nothing to do"
		exitScript 0
	fi

	logSuccess "${user_account} found"
}

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Password Operations
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

# Decodes the new password from base64
decodeNewPassword() {
	logMe "Decoding new password..."

	new_decoded_pw=$(echo "$new_encoded_pw" | /usr/bin/base64 --decode)

	# Empty means the decode went sideways
	if [[ -z "$new_decoded_pw" ]]; then
		logError "Failed to decode new password"
		exitScript 1
	fi

	logSuccess "New password decoded"
}

# Checks if the new password already works, so we can skip the change
checkNewPasswordAlreadySet() {
	logMe "Checking current password for ${user_account}..."

	# Already set, our work here is done
	if /usr/bin/dscl . auth "$user_account" "$new_decoded_pw" >/dev/null 2>&1; then
		logSuccess "New password already set, no change needed"
		exitScript 0
	fi

	logMe "New password not set yet"
}

# Tries each base64 old password (comma-separated) until one authenticates
tryOldPasswords() {
	logMe "Checking old password(s)..."

	local -a old_encoded_array
	local encoded_pw
	local decoded_pw

	# Split the comma-separated list into an array
	old_encoded_array=("${(@s:,:)old_encoded_pw}")

	for encoded_pw in "${old_encoded_array[@]}"; do
		decoded_pw=$(echo "$encoded_pw" | /usr/bin/base64 --decode)

		# Skip anything that didn't decode
		if [[ -z "$decoded_pw" ]]; then
			logWarn "Skipping an old password that failed to decode"
			continue
		fi

		# First one that works wins
		if /usr/bin/dscl . auth "$user_account" "$decoded_pw" >/dev/null 2>&1; then
			logSuccess "Old password verified for ${user_account}"
			matched_old_pw="$decoded_pw"
			return
		fi
	done

	logError "None of the old passwords could be verified"
	exitScript 1
}

# Changes the account password from the matched old one to the new one
changePassword() {
	logMe "Changing password for ${user_account}..."

	local rc

	/usr/bin/dscl . -passwd "/Users/${user_account}" "$matched_old_pw" "$new_decoded_pw"
	rc=$?

	if [[ $rc -eq 0 ]]; then
		logSuccess "Password change succeeded"
	else
		logError "Password change failed (exit code ${rc})"
		exitScript 1
	fi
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

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Begin Log
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

logMe "================================================================" "banner"
logMe " ${user_account} Account Password Update" "banner"
logMe "================================================================" "banner"
logMe ""

logSuccess "Logged in user: $logged_in_user"
logSuccess "User home: $user_home"
logMe ""

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Validation
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

# Check what Jamf sent and that the account is here
checkParameters
logMe ""
checkAccountExists
logMe ""

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Change Password
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

logMe "----------------------------------------------------------------" "banner"
logMe " Password Change" "banner"
logMe "----------------------------------------------------------------" "banner"
logMe ""

# Decode, see if it's already done, find the old one, then swap
decodeNewPassword
logMe ""
checkNewPasswordAlreadySet
logMe ""
tryOldPasswords
logMe ""
changePassword

####################################################################################################
#
# Exit
#
####################################################################################################

exitScript 0
