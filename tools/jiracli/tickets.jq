# Input: array of issues. Args: $server, $subtasks (yes|no), $open (hide closed subtasks), $limit, $plain, $title
def closed: .fields.status.statusCategory.key == "done";
def clean: gsub("[[:cntrl:]]"; " ");
def pad($n): . + (" " * ([$n - length, 0] | max));
def line($level; $note):
  {level: $level, key, status: .fields.status.name, text: ((.fields.summary | clean) + $note)};

. as $all
| ([$all[].key]) as $listed
| ([$all[] | select(.fields.issuetype.subtask)]) as $subs
| (reduce $all[] as $i ({seen: [], groups: []};
    if ($i.fields.issuetype.subtask | not) then
      .groups += [[($i | line(0; "")),
        ($i.fields.subtasks[]? | select($subtasks == "yes" and ($open == "no" or (closed | not))) | line(1; ""))]]
    elif $subtasks == "no" then .
    else $i.fields.parent as $p
      | if (($listed | index($p.key)) or (.seen | index($p.key))) then .
        else .seen += [$p.key]
          | .groups += [[($p | line(0; "  (listed for its subtasks)")),
              ($subs[] | select(.fields.parent.key == $p.key) | line(1; ""))]]
        end
    end) | .groups) as $groups
| ($groups[:$limit]) as $shown
| ([$shown[][] | .key | length] | max // 0) as $kw
| ([$shown[][] | .status | length] | max // 0) as $sw
| (if $plain == "yes" then empty else
    "\($title): \($shown | length)" +
    (if ($groups | length) > $limit then " of \($groups | length)" else "" end) +
    (if ($groups | length) == 1 then " ticket" else " tickets" end) +
    (if ($groups | length) > $limit then " (-l prints more)" else "" end) end),
  ($shown[][] | ("\t" * .level) +
    (if $plain == "yes" then [.key, .status, "\($server)/browse/\(.key)", .text] | join("\t")
     else [(.key | pad($kw)), (.status | pad($sw)), ("\($server)/browse/\(.key)" | pad(($server | length) + 8 + $kw)), .text] | join("  ") end))
