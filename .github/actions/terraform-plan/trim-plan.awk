# Makes a rendered plan quicker to review: lists the changed resources first, and hides the metadata of each updated
# helm_release. Terraform prints a release's old notes and values there as "-> (known after apply)" on any update, which
# reads as a deletion but isn't one. A metadata block that ends any other way is kept.

function flush_held() {
  if (held != "") body = body held
  held = ""
}

/^  # .* (will|must) be / { changes = changes substr($0, 3) "\n" }

/^[-+~\/ ]+ resource "/ { in_release = ($0 ~ /resource "helm_release"/) }

in_release && /^      ~ metadata +=/ { holding = 1 }

holding {
  held = held $0 "\n"
  if ($0 ~ /^        [}\]]/) {
    if ($0 ~ /^        [}\]] -> \(known after apply\)$/) {
      held = ""
      body = body "        # (metadata hidden, all known after apply)\n"
    }
    flush_held()
    holding = 0
  }
  next
}

{ body = body $0 "\n" }

END {
  flush_held()
  if (changes != "") printf "Changed resources:\n\n%s\n", changes
  printf "%s", body
}
