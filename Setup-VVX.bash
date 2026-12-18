#!/bin/bash
#
# For usage, look for usage_string= near the bottom, or run this script with no
# arguments.


function main() {
    case "${EUID}" in
        0)
            debug "Currently running with sufficient user account:  '${USER}' (${EUID})"
            true
            ;;
        *)
            fail "Run this script as root."
            ;;
    esac

    cd "${work_dir}" || fail "Failed to enter configuration directory."

    # Handle option flags and gather positional parameters.
    mode='fragmentary'
    positional=()
    for arg in "${@}"; do
        case "${arg}" in
            '-h')
                output "${usage_string}"
                exit 0
                ;;
            '-u')
                mode='unified'
                ;;
            *)
                positional+=( "${arg}" )
                ;;
        esac
    done

    # Handle positional parameters.
    parameter_count_actual="${#positional[@]}"
    case "${mode}" in
        'fragmentary')
            mac_raw="${positional[0]}"
            ext_raw="${positional[1]}"
            name="${positional[2]}"
            forward="${positional[3]}"
            parameter_count_expected=4
            ;;
        'unified')
            ext_raw="${positional[0]}"
            forward="${positional[1]}"
            parameter_count_expected=2
            # Use extension number as personal name.  (Display it on the phone.)
            name="${ext_raw}"
            # Don't use all zeroes; that's reserved for the template file.
            mac_raw="${mac_unified}"
            ;;
        *)
            fail "Unknown mode:  '${mode}'"
            ;;
    esac
    if ! test "${parameter_count_expected}" == "${parameter_count_actual}"; then
        output "${usage_string}"
        fail "Received ${parameter_count_actual} of ${parameter_count_expected} positional parameters."
    fi

    # The extension number gets used in SQL queries.  Caution is due.
    ext="$(head -n 1 <<< "${ext_raw}" | grep '^[0-9]*$')"

    # Don't use the extension if we had to fix it.  Tell someone it was wrong.
    if ! test "${ext_raw}" == "${ext}"; then
        fail "Invalid extension detected:  '${ext_raw}'"
    fi

    # Validate MAC address as specified.  (The expression could be shorter if
    # this went after the conversion step, but I would rather give direct
    # feedback on the string specified by the user.)
    if ! [[ "${mac_raw}" =~ ^([a-fA-F0-9]{2}[:;.]?){6}$ ]]; then
        fail "Invalid MAC address specified:  '${mac_raw}'"
    fi

    # Convert MAC address to lowercase and remove symbols.
    mac_lower="$( tr '[:upper:]' '[:lower:]' <<< "${mac_raw}" )" \
        || fail "Failed to lowercase MAC address."
    mac="$( tr -d ';:.' <<< "${mac_lower}" )" \
        || fail "Failed to depunctuate MAC address."

    # Explicitly empty the real output target variables to avoid cleanup after
    # failure, until, in order:
    #
    #   1.  We have a write lock.
    #   2.  We see the files do not already exist.
    conf_by_ext=
    conf_by_mac=
    conf_unified=

    # Set "_tentative" variables to check whether the files exist.
    conf_by_mac_tentative="${mac}.cfg"
    conf_by_ext_tentative="reg-basic-VVX-${ext}.cfg"
    if test 'unified' == "${mode}"; then
        # Give the fragmentary files a different extension if they are not the final product.
        conf_by_mac_tentative="${mac}.xml"
        conf_by_ext_tentative="reg-basic-VVX-${ext}.xml"
        conf_unified_tentative="${ext}-unified.cfg"
    fi

    lock                        # Requirement #1 before write operations.
    check_overwrite             # Requirement #2 before write operations.

    # We are locked for writing and the files do not yet exist.  Declare write
    # targets here.
    conf_by_ext="${conf_by_ext_tentative}"
    conf_by_mac="${conf_by_mac_tentative}"
    if test 'unified' == "${mode}"; then
        conf_unified="${conf_unified_tentative}"
    fi

    check_parameters
    check_requirements
    find_db_password_file
    check_db
    check_extension

    # Get the SIP password from the ps_auths table
    debug "Retrieving SIP password for extension ${ext} from database."
    sip_password="$( get_sip_password )" || fail "Failed to retrieve SIP password for extension ${ext} from database.  (outer)" "${?}"
    check_password
    debug "Retrieved password for extension ${ext}"

    # Do the thing.
    write_conf

    # All write operations must be above this line.
    unlock

    debug "Done!"
}


function check_overwrite() {
    for target_file in "${conf_by_mac_tentative}" "${conf_by_ext_tentative}" "${conf_unified_tentative}"; do
        if test -e "${target_file}"; then
            if grep -q '\.xml$' <<< "${target_file}"; then
                # 1.  Extension indicates that this is not a finished product.
                # 2.  We have write lock, so no other instance should be targeting this file.
                warn "Detected stale intermediate configuration file; will overwrite:  '${target_file}'"
                ls -l "${target_file}" || fail "Failed to gather information about stale file."
                continue
            fi
            fail "Refusing to overwrite file:  '${target_file}'"
        fi
    done
}


function check_parameters() {
    # Mode determines the set of required (variables derived from) arguments.
    case "${mode}" in
        'fragmentary')
            required=( mac ext name forward )
            ;;
        'unified')
            required=( ext forward )
            ;;
        *)
            fail "Unknown mode:  '${mode}'"
            ;;
    esac

    # Check required (variables derived from) arguments.
    for req in "${required[@]}"; do
        if test '' == "${!req}"; then
            output "${usage_string}"
            fail "Did not find parameter:  '${req}'"
        fi
    done
}


function check_requirements() {
    required_commands=(
        xmlstarlet
    )
    for required_command in "${required_commands[@]}"; do
        if ! type "${required_command}" >/dev/null 2>&1; then
            fail "Required command missing:  '${required_command}'"
        fi
    done
}


function find_db_password_file() {
    for candidate in "${db_password_files[@]}"; do
        if test -s "${candidate}"; then
            db_password_file="${candidate}"
            debug "Using database password file:  '${db_password_file}'"
            return 0
        fi
    done
    fail "Found no database password file.  Looked for:  ${db_password_files[*]}"
}


function check_db() {
    debug "Testing database connection..."
    if ! db_query "SELECT 1;" > /dev/null; then
        fail "Cannot connect to database."
    fi
}


function check_extension() {
    debug "Checking if extension ${ext} exists in database..."
    if ! test "${ext}" == "$(
        db_query "SELECT id FROM ps_auths WHERE id = :'ext';" "ext=${ext}"
    )"; then
        output "Available extensions:"
        db_query "SELECT id FROM ps_auths ORDER BY id;" \
            || fail "Failed to list extensions."
        fail "Extension ${ext} may not exist in the ps_auths table."
    fi
}


check_password() {
    if test '' == "${sip_password}"; then
        fail "Retrieved password for extension is empty for extension:  ${ext}"
    fi
}


function get_sip_password() {
    db_query "SELECT password FROM ps_auths WHERE id = :'ext';" "ext=${ext}"; ret="${?}"

    if ! test 0 == "${ret}"; then
        error "Failed to retrieve SIP password from database."
        return "${ret}"
    fi
}


# db_query <query> [var=value] [...]
#
# Example:  db_query "SELECT :'x';" 'x=1'
function db_query() {
    query="${1}"
    shift 1
    sql_vars=()
    for arg in "${@}"; do
        sql_vars+=( '-v' "${arg}" )
    done

    PGPASSWORD="$(cat "${db_password_file}")" \
    psql -wXqtA -v 'ON_ERROR_STOP=1' -h 127.0.0.1 -U asterisk -d asterisk \
        "${sql_vars[@]}" \
        <<< \
        "${query}" \
    ; local ret="${?}"

    return "${ret}"
}


function write_conf() {
    write_conf_fragmentary
    if test 'unified' == "${mode}"; then
        write_conf_unified
        remove_conf_fragmentary \
            || fail "Failed to remove intermediate configuration after writing unified configuration."
    fi
}


function write_conf_fragmentary() {
    write_conf_by_mac
    write_conf_by_ext
}


function write_conf_by_mac() {
    cp "${template_by_mac}" "${conf_by_mac}" \
        || fail "Failed to create new configuration file from template for mac:  ${mac}"

    if grep -qi '^y' <<< "${forward}"; then
        debug "Enabling forward button for ext ${ext} on phone ${mac}."
        sed -i "s/${conf_forward_no}/${conf_forward_yes}/" "${conf_by_mac}" \
            || fail "Failed to enable forward button for ext ${ext} on phone ${mac}."
    fi

    sed -i "s/${template_by_ext}/${conf_by_ext}/" "${conf_by_mac}" \
        || fail "Failed to set extension reference for ext ${ext} on phone ${mac}."

    control_access "${conf_by_mac}"
    validate_conf "${conf_by_mac}"
}


function write_conf_by_ext() {
    cp "${template_by_ext}" "${conf_by_ext}" \
        || fail "Failed to create new configuration from template for ext:  ${ext}"

    for ext_attribute in "${ext_attributes[@]}"; do
        xml_set_attribute "${ext_attribute}" "${ext}" "${conf_by_ext}"
    done
    xml_set_attribute "${sip_password_attribute}" "${sip_password}" "${conf_by_ext}"
    xml_set_attribute "${name_attribute}" "${name}" "${conf_by_ext}"
    control_access "${conf_by_ext}" 
    validate_conf  "${conf_by_ext}"
}


function write_conf_unified() {
    ugly_output="$(combine_conf)" \
        || fail "Failed to combine configuration files."
    xmlstarlet format <<< "${ugly_output}" > "${conf_unified}" \
        || fail "Failed to make unified configuration file pretty."
    control_access "${conf_unified}"
    validate_conf "${conf_unified}"
}


function xml_set_attribute() {
    attribute="${1}"
    value="${2}"
    file="${3}"
    debug "Adjusting XML file:  '${file}'"
    debug "Setting attribute:  '${attribute}'"
    xmlstarlet edit -L -u "${attribute}" -v "${value}" "${file}" \
        || fail "Failed to set attribute to value in XML file:  attribute='${attribute}'; file='${file}'"
}


function remove_conf_fragmentary() {
    remove_conf_arbitrary "${conf_by_mac}" "${conf_by_ext}"
}


remove_conf_unified() {
    remove_conf_arbitrary "${conf_unified}"
}


remove_conf_arbitrary() {
    confs=( "${@}" )
    rm_ret=0
    ret=0
    for conf in "${confs[@]}"; do
        if test '' == "${conf}"; then
            continue
        fi
        rm -f -- "${conf}"; rm_ret="${?}"
        if ! test 0 == "${rm_ret}"; then
            error "Failed to remove configuration file:  '${conf}'"
            ret="${rm_ret}"
        fi
    done
    return "${ret}"
}


function control_access() {
    access_target="${1}"

    debug "Setting file perms for:  '${access_target}'"

    chown ':PlcmSpIp' "${access_target}" \
        || fail "Failed to set file ownership for:  '${access_target}'"
    chmod '750' "${access_target}" \
        || fail "Failed to set file permissions for:  '${access_target}'"
}


function combine_conf() {
    targets=()
    # xmlstarlet pulls a comma separated string from a named attribute, then
    # mapfile breaks it on the commas.
    mapfile -t -d , targets < <(
        xmlstarlet select -t -v "${include_attribute}" "${conf_by_mac}"
    )
    if test 0 == "${#targets[@]}"; then
        error "Failed to find any component configuration files to include."
        return 1
    fi

    for target in "${targets[@]}"; do
        if ! xmlstarlet validate "${target}" >/dev/null; then
            error "Invalid component configuration file:  '${target}'"
            return 1
        fi
    done

    # This approach (GIGO) is fine if the component files never disagree about
    # attribute values.  Disagreements will be silently ignored.  The phone
    # will pick a value arbitrarily.
    if ! printf '%s\n' "${polycom_head}"; then
        error "Failed to output conf head."
        return 1
    fi
    if ! xmlstarlet select -t -c '/*/*' "${targets[@]}"; then
        error "Failed to compile configuration."
        return 1
    fi
    if ! printf '%s\n' "${polycom_tail}"; then
        error "Failed to output conf tail."
        return 1
    fi
}


function validate_conf() {
    conf="${1}"
    xmlstarlet validate "${conf}" >/dev/null \
        || fail "Configuration fails validation:  ${conf}"
}


function lock() {
    if ! test 'unlocked' == "${lock_status}"; then
      fail "Attempted to lock twice."
    fi
    touch "${lock_file}" \
        || fail "Failed to touch lock file."
    eval "exec ${lock_fd}>>'${lock_file}'" \
        || fail "Failed to open file descriptor for lock file."
    flock -n "${lock_fd}" \
        || fail "Failed to acquire lock."
    debug "Lock acquired."
    echo "${$}" > "${lock_file}" \
        || fail "Failed to write PID to lock file."
    lock_status='locked'
}


function unlock() {
    debug "Dropping lock."
    unlock_no_fail || fail "Failed to drop lock."
    debug "Lock dropped."
}


function unlock_no_fail() {
    if test 'unlocked' == "${lock_status}"; then
        unlock_ret=0
    else
        flock -u "${lock_fd}"; unlock_ret="${?}"
        lock_status='unlocked'
    fi

    return "${unlock_ret}"
}


function handle_signals() {
    fail "Disruptive signal detected.  Cleaning up and exiting."
}


function output() {
    printf '%s\n' "${1}"
}


function warn() {
    output "WARNING:  ${1}" >&2
}


function error() {
    output "ERROR:  ${1}" >&2
}


function debug() {
    if test 'DEBUG' = "${DEBUG}"; then
        output "DEBUG:  ${1}"
    fi
}


function fail() {
    error "${1}"
    if test 'locked' == "${lock_status}"; then
        remove_conf_fragmentary
        remove_conf_unified
        unlock_no_fail
    fi
    exit "${2:-1}"
}


work_dir='/etc/asterisk/phones'
template_by_mac='000000000000-VVX.cfg'
template_by_ext='reg-basic-VVX-0000.cfg'
conf_forward_no='features-VVX.cfg'
conf_forward_yes='features-VVX-FW.cfg'
mac_unified='feedfacebeef'

# Password for database user "asterisk".  First match wins.
db_password_files=(
    '/etc/postgresql/secret.pgasterisk'     # T5.0.7 and later
    '/etc/postgresql/secret.asterisk'       # T5.0.0 through T5.0.6
)

polycom_head="$(
cat << EOF
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<polycomConfig xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xsi:noNamespaceSchemaLocation="polycomConfig.xsd">
EOF
)"

polycom_tail="$(
cat << EOF
</polycomConfig>
EOF
)"

sip_password_attribute='/polycomConfig/reg/@reg.1.auth.password'
ext_attributes=(
    '/polycomConfig/reg/@reg.1.address'
    '/polycomConfig/reg/@reg.1.auth.userId'
    '/polycomConfig/reg/@reg.1.extension'
)
name_attribute='/polycomConfig/reg/@reg.1.label'
include_attribute='/APPLICATION/@CONFIG_FILES'


usage_string="$(cat << EOF

Usage:

    Setup-VVX.bash <mac> <ext> <name> <forward>

      On site (default) mode.  This should produce a pair of configuration
      files suitable for a hard phone with access to the provisioning server
      and appropriate DHCP options.  A lot of the actual configuration will be
      fetched by the phone from the provisioning server.  The personal name
      should be displayed on the phone.

      Parameters:

          mac     : MAC address of phone
          ext     : extension to assign to phone
          name    : name of person using the phone
          forward : 'y' (yes) or 'n' (no) to configuration for a forward button

      Output:

          \${mac}.cfg
          reg-basic-VVX-\${ext}.cfg

    Setup-VVX.bash -u <ext> <forward>

      Unified mode.  This should produce a single configuration file suitable
      for a hard phone with no access to a provisioning server.  The entire
      configuration is included in one file.  The extension number should be
      displayed on the phone.

      Parameters:

          -u      : selects unified mode
          ext     : extension to assign to phone
          forward : 'y' (yes) or 'n' (no) to configuration for a forward button

The SIP password will be automatically retrieved from the ps_auths table in
either case.  It is no longer a positional parameter.

EOF
)
"
# Don't strip that newline between end parenthesis and quote.


lock_file='/run/lock/Setup-VVX.bash.lock'
lock_fd='3'
lock_status='unlocked'


trap handle_signals INT TERM
main "${@}"
