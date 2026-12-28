#!/usr/bin/env bash

# snap_clean.sh – Snap maintenance functions for UCM
# Preserves administrator refresh.retain policy and keeps at least 1 rollback
# revision for each active snap package.
# Returns: 0 = success, 2 = snap not installed, 1 = error

snap_maintenance() {
    if ! command -v snap &>/dev/null; then
        return 2
    fi

    local failures=0
    echo "${MSG[snap_up]:---- Updating Snaps ---}"
    if ! run_cmd snap refresh; then
        echo "Error: snap refresh failed; skipping old revision cleanup." >&2
        return 1
    fi

    echo "${MSG[snap_cln]:---- Removing Old Snap Revisions ---}"
    local snap_list_out removable_list
    if snap_list_out="$(LC_ALL=C snap list --all 2>/dev/null)"; then
        if [[ -z "$snap_list_out" || "$snap_list_out" == *"No snaps are installed"* ]]; then
            return 0
        fi
        # Validate header schema (Name, Rev, Notes), ensure package has an active revision,
        # and keep the newest disabled revision as a rollback safeguard.
        if removable_list="$(printf '%s\n' "$snap_list_out" | awk '
            NR == 1 {
                for (i = 1; i <= NF; i++) {
                    if ($i == "Name") name_col = i
                    else if ($i == "Rev") rev_col = i
                    else if ($i == "Notes") notes_col = i
                }
                if (!name_col || !rev_col || !notes_col) exit 2
                next
            }
            NF < notes_col { next }
            {
                name = $(name_col)
                rev = $(rev_col)
                notes = $(notes_col)
                if (rev !~ /^[0-9]+$/) next
                if (notes ~ /(^|,)disabled(,|$)/) {
                    dis_count[name]++
                    dis_revs[name, dis_count[name]] = rev + 0
                } else {
                    has_active[name] = 1
                }
            }
            END {
                for (name in dis_count) {
                    if (!has_active[name] || dis_count[name] <= 1) continue
                    # Find highest disabled revision to preserve for rollback
                    max_rev = -1
                    for (j = 1; j <= dis_count[name]; j++) {
                        if (dis_revs[name, j] > max_rev) max_rev = dis_revs[name, j]
                    }
                    for (j = 1; j <= dis_count[name]; j++) {
                        if (dis_revs[name, j] != max_rev) {
                            print name, dis_revs[name, j]
                        }
                    }
                }
            }
        ')"; then
            local snapname revision
            while read -r snapname revision; do
                if [[ -n "$snapname" && -n "$revision" ]]; then
                    run_cmd snap remove "$snapname" --revision="$revision" || ((failures++))
                fi
            done <<< "$removable_list"
        else
            echo "Warning: unexpected 'snap list --all' output format; skipping revision removal." >&2
            ((failures++))
        fi
    else
        echo "Error: unable to list snap revisions." >&2
        ((failures++))
    fi

    (( failures == 0 ))
}
