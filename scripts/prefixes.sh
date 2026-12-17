#!/usr/bin/env bash
# Sourced by tubular.tmux. tmux remembers the active table, not which key
# entered it, so each independently colored prefix needs a distinct table.

__tubular_compile_prefixes() {
  local legacy keys key table color fg extra match
  local names='' labels='' colors='' foregrounds=''
  legacy=$(get_tmux_option @tubular_prefix_key '')
  keys=$(get_tmux_option @tubular_prefixes '')
  read -r -a prefix_keys <<< "$keys"
  prefix_tables=()
  for key in "${prefix_keys[@]}"; do
    read -r table color fg extra <<< "$(get_tmux_option "@tubular_prefix_$key" '')"
    # Table names go into both a tmux command and a format. Never interpolate
    # arbitrary input there. Validate the entire map before changing bindings.
    if [[ ! $table =~ ^[a-zA-Z0-9_][a-zA-Z0-9_-]*$ || $table == root ||
          $key == Any || -n $extra || " ${prefix_tables[*]} " == *" $table "* ]]; then
      tmux display-message "tubular: expected a unique non-root table [color [fg]] in @tubular_prefix_$key"
      return 1
    fi
    prefix_tables+=("$table")
    # Flat, mutually exclusive expressions avoid tmux's format nesting limit.
    match="#{==:#{client_key_table},$table}"
    names+="#{?$match,$table,}"
    labels+="#{?$match,$key,}"
    colors+="#{?$match,${color:-$prefix_color},}"
    foregrounds+="#{?$match,${fg:-$prefix_fg},}"
  done

  # Keep the native prefix table and allow existing single-key configs to
  # add extra prefixes without repeating their main key in the new list.
  if [[ " ${prefix_tables[*]} " != *' prefix '* ]]; then
    if [[ -n $legacy && " ${prefix_keys[*]} " != *" $legacy "* ]]; then
      prefix_keys+=("$legacy")
      prefix_tables+=(prefix)
    else
      legacy=''
    fi
    match='#{==:#{client_key_table},prefix}'
    names+="#{?$match,prefix,}"
    labels+="#{?$match,$legacy,}"
    colors+="#{?$match,$prefix_color,}"
    foregrounds+="#{?$match,$prefix_fg,}"
  fi
  tmux set-option -g @tubular_prefix_name "$names"
  tmux set-option -g @tubular_active_prefix_key "$labels"
  tmux set-option -g @_tubular_prefix_bg_live "$colors"
  tmux set-option -g @_tubular_prefix_fg_live "$foregrounds"
  prefix_live='#{!=:#{E:@tubular_prefix_name},}'
  prefix_bg_live='#{E:@_tubular_prefix_bg_live}'
  prefix_fg_live='#{E:@_tubular_prefix_fg_live}'
}

__tubular_bind_prefixes() {
  local i key table opt native previous binding
  local old_keys old_tables old_targets owned=()
  read -r -a old_targets <<< "$(get_tmux_option @_tubular_root_tables '')"
  read -r -a old_keys <<< "$(get_tmux_option @_tubular_root_keys '')"
  read -r -a old_tables <<< "$(get_tmux_option @_tubular_any_tables '')"
  # On reload only remove bindings we installed, never a user's replacement.
  for i in "${!old_keys[@]}"; do
    key=${old_keys[i]}
    [[ " ${prefix_keys[*]} " == *" $key "* ]] && continue
    binding=$(tmux list-keys -T root "$key" 2>/dev/null)
    if [[ $binding == *" switch-client -T ${old_targets[i]} \; refresh-client" ]]; then
      tmux unbind-key -T root "$key"
    fi
  done
  for table in "${old_tables[@]}"; do
    [[ " ${prefix_tables[*]} " == *" $table "* ]] && continue
    binding=$(tmux list-keys -T "$table" Any 2>/dev/null)
    [[ $binding == *' Any refresh-client' ]] && tmux unbind-key -T "$table" Any
  done

  for i in "${!prefix_keys[@]}"; do
    key=${prefix_keys[i]}
    table=${prefix_tables[i]}
    tmux bind-key -n "$key" "switch-client -T $table ; refresh-client" || return 1
    # Unmatched keys (including Escape) reset the table before this repaint.
    # Preserve custom catch-alls, especially those redispatching the event.
    binding=$(tmux list-keys -T "$table" Any 2>/dev/null)
    if [[ -z $binding ]]; then
      tmux bind-key -T "$table" Any refresh-client || return 1
      owned+=("$table")
    elif [[ " ${old_tables[*]} " == *" $table "* && $binding == *' Any refresh-client' ]]; then
      owned+=("$table")
    fi
  done
  tmux set-option -g @_tubular_root_keys "${prefix_keys[*]}"
  tmux set-option -g @_tubular_root_tables "${prefix_tables[*]}"
  tmux set-option -g @_tubular_any_tables "${owned[*]}"

  # Native prefixes preempt root bindings. Restore them when no longer owned.
  for opt in prefix prefix2; do
    native=$(tmux show-options -gv "$opt")
    previous=$(get_tmux_option "@_tubular_native_$opt" '')
    if [[ $native == None && -n $previous ]]; then native=$previous; fi
    if [[ $native != None && ( " ${prefix_keys[*]} " == *" $native "* ||
          ( $opt == prefix && " ${prefix_tables[*]} " == *' prefix '* ) ) ]]; then
      tmux set-option -g "@_tubular_native_$opt" "$native"
      tmux set-option -g "$opt" None
    elif [[ -n $previous ]]; then
      tmux set-option -g "$opt" "$native"
      tmux set-option -gu "@_tubular_native_$opt"
    fi
  done
}
