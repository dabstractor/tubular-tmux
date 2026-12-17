#!/usr/bin/env bash
# Sourced by tubular.tmux. tmux remembers the active table, not which key
# entered it, so each independently colored prefix needs a distinct table.

# Compile one style for either a root leader or an existing table. Only
# leaders go into prefix_keys/prefix_tables (the binding ownership lists).
__tubular_add_style() {
  local table=$1 name=$2 key=$3 color=$4 fg=$5 bold pane_fg pane_color match suffix=''
  local opt="@tubular_${name}"
  if [[ ! $table =~ ^[a-zA-Z0-9_][a-zA-Z0-9_-]*$ || $table == root ||
        ! $name =~ ^[a-zA-Z0-9_][a-zA-Z0-9_-]*$ || " $registered " == *" $table "* ]]; then
    tmux display-message "tubular: expected a unique non-root table and style name: $table:$name"
    return 1
  fi
  registered+=" $table"
  [[ -n $color ]] || color=$(get_tmux_option "${opt}_color" "$prefix_color")
  [[ -n $fg ]] || fg=$(get_tmux_option "${opt}_status_fg" "$prefix_fg")
  bold=$(get_tmux_option "${opt}_extra_bold" "$prefix_extra_bold")
  if [[ $bold != 0 && $bold != 1 ]]; then
    tmux display-message "tubular: expected 0 or 1 in ${opt}_extra_bold"
    return 1
  fi
  # Flat, mutually exclusive expressions avoid tmux's format nesting limit.
  match="#{==:#{client_key_table},$table}"
  names+="#{?$match,$table,}"
  labels+="#{?$match,$key,}"
  colors+="#{?$match,$color,}"
  foregrounds+="#{?$match,$fg,}"
  fills+="#{?$match,$bold,}"

  # An omitted channel leaves the live base style visible underneath.
  pane_fg=$(get_tmux_option "${opt}_pane_fg" "$prefix_pane_fg")
  pane_color=$(__tubular_pane_background "$name" "$color" '' "$prefix_pane_bg")
  [[ -n $pane_fg ]] && suffix+="#,fg=$pane_fg"
  [[ -n $pane_color && $pane_bg != off ]] && suffix+="#,bg=$pane_color"
  if [[ -n $suffix ]]; then
    overrides+="#{?#{==:#{E:@_tubular_pane_table},$table},$suffix,}"
  fi
}

__tubular_compile_prefixes() {
  local legacy keys key table color fg extra spec registered=''
  local names='' labels='' colors='' foregrounds='' fills='' overrides=''
  local tables=()
  legacy=$(get_tmux_option @tubular_prefix_key '')
  keys=$(get_tmux_option @tubular_prefixes '')
  read -r -a prefix_keys <<< "$keys"
  prefix_tables=()
  for key in "${prefix_keys[@]}"; do
    read -r table color fg extra <<< "$(get_tmux_option "@tubular_prefix_$key" '')"
    # Table names go into both a tmux command and a format. Never interpolate
    # arbitrary input there. Validate the entire map before changing bindings.
    if [[ $key == Any || -n $extra ]]; then
      tmux display-message "tubular: expected a unique non-root table [color [fg]] in @tubular_prefix_$key"
      return 1
    fi
    __tubular_add_style "$table" "$table" "$key" "$color" "$fg" || return 1
    prefix_tables+=("$table")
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
    __tubular_add_style prefix prefix "$legacy" '' '' || return 1
  fi
  read -r -a tables <<< "$(get_tmux_option @tubular_tables '')"
  for spec in "${tables[@]}"; do
    __tubular_add_style "${spec%%:*}" "${spec#*:}" '' '' '' || return 1
  done
  tmux set-option -g @_tubular_pane_override "$overrides"
  tmux set-option -g @_tubular_prefix_fill "$fills"
  prefix_fill_live='#{E:@_tubular_prefix_fill}'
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
