#!/usr/bin/env bash
# Sourced by tubular.tmux. Only tmux commands run on keypress or timeout.

# A live color isn't known at load time. Precompute the 256 possible results
# for each channel. tmux reads a byte from the pane's last matching record,
# takes the first 2*(byte+1) digits of the lookup, then keeps the last two.
__tubular_state_lookup() {
  local i channel byte source offset
  printf '##'  # literal hash before the three hex pairs in the tmux format
  for i in 1 2 3; do
    channel=$((16#${bg:2*i-1:2}))
    tmux set-option -g "@_tubular_mix_$i" "$(
      for ((byte=0; byte<256; byte++)); do
        __tubular_mix_channel "$channel" "$byte"
      done
    )" || return 1
    source='#{s/^.*#{pane_id}=.(..)(..)(..) .*$/\'"$i"'/:@_tubular_states}'
    offset="#{e|*:2,#{e|+:0x$source,1}}"
    printf '%s' "#{=-2:#{=/$offset/:@_tubular_mix_$i}}"
  done
}

__tubular_install_state_surface() {
  local enabled state_bg record view sync hook
  local hooks=(after-set-option after-refresh-client client-attached client-detached
               client-session-changed client-active session-window-changed
               window-pane-changed window-layout-changed pane-mode-changed)
  normal_bg_live='#{@_tubular_normal_pane_bg}'
  enabled=$(get_tmux_option @tubular_state_pane_tint "$pane_tint")
  state_bg=$(get_tmux_option @tubular_state_pane_bg '')
  if [[ $pane_bg == off || ( -z $state_bg && ( $enabled != on || ! $bg =~ ^#[[:xdigit:]]{6}$ ) ) ]]; then
    # Only remove hooks on a server where this feature was installed.
    __tubular_is_set @_tubular_state_view || return 0
    for hook in "${hooks[@]}"; do
      tmux set-hook -gu "${hook}[8473]"
    done
    tmux set-option -gu @_tubular_state_view
    tmux set-option -gu @_tubular_states
    return 0
  fi

  # Snapshot only pane IDs and validated RGB, never arbitrary format output.
  # The most recently active client with a state wins on a shared pane. Keep
  # this separate from held tables: a persistent state needs no repeat timer.
  if [[ -n $state_bg ]]; then
    record='#{?#{E:@tubular_state_color},#{pane_id}=1 ,}'
  else
    state_bg=$(__tubular_state_lookup) || return 1
    record='#{?#{m/r:^#[[:xdigit:]]{6#}$,#{E:@tubular_state_color}},#{pane_id}=#{E:@tubular_state_color} ,}'
  fi
  view='#{L/tr:#{S:#{?#{==:#{session_name},#{client_session}},'"$record"',}}}'
  tmux set-option -g @_tubular_state_view "$view"
  tmux set-option -g @_tubular_state_bg "$state_bg"
  normal_bg_live='#{?#{m:*#{pane_id}=*,#{@_tubular_states}},#{E:@_tubular_state_bg},#{@_tubular_normal_pane_bg}}'
  sync='if-shell -F "#{!=:#{E:@_tubular_state_view},#{@_tubular_states}}" { set-option -gF @_tubular_states "#{E:@_tubular_state_view}" ; set-option -g window-active-style "#{E:@_tubular_surface}" }'
  for hook in "${hooks[@]}"; do
    tmux set-hook -g "${hook}[8473]" "$sync" || return 1
  done
  tmux set-option -gF @_tubular_states '#{E:@_tubular_state_view}'
}

__tubular_install_surfaces() {
  local base=$1 repaint view sync delay tick refresh hook old
  # Ordinary refresh-client (including refresh-client -t from a helper) and
  # both public callbacks share one reconciliation path.
  tmux set-option -g @tubular_refresh 'refresh-client'
  tmux set-option -g @tubular_end 'switch-client -T root ; refresh-client'

  # L: changes the client context, NOT the target pane. Resolve each client's
  # session's current pane inside S:. The last matching record wins for a
  # shared pane (least to most recently active client). No user text or
  # session names are stored in the snapshot or interpolated into commands.
  view='#{L/tr:#{?#{E:@tubular_prefix_name},#{client_pid}.#{S:#{?#{==:#{session_name},#{client_session}},#{pane_id},}}=#{client_key_table} ,}}'
  tmux set-option -g @_tubular_view "$view"
  tmux set-option -g @_tubular_pane_table '#{s/^.*#{pane_id}=([^ ]+) .*$/\1/:@_tubular_held}'
  tmux set-option -g @_tubular_surface "$base"'#{?@_tubular_held,#{E:@_tubular_pane_override},}'
  repaint='set-option -g window-active-style "#{E:@_tubular_surface}"'

  # A bound command bypasses Any; repeat expiry and detach don't even run a
  # binding. While a registered table is held, compare the live view with the
  # last paint. Never restore a saved color or force a client back to root.
  # Re-setting the template invalidates tmux's pane style cache for all panes.
  sync='if-shell -F "#{!=:#{E:@_tubular_view},#{@_tubular_held}}" { set-option -gF @_tubular_held "#{E:@_tubular_view}" ; '"$repaint"' }'
  # -C expands its argument when scheduled. Escape the hash to look up the
  # current tick at execution, including across a reload. One timer per server.
  delay="run-shell -bC -d 0.05 'run-shell -C \"##{@_tubular_tick}\"'"
  tick="$sync ; "'if-shell -F "#{@_tubular_held}" { '"$delay"' } { set-option -gu @_tubular_watching }'
  tmux set-option -g @_tubular_tick "$tick"
  refresh="$sync ; "'if-shell -F "#{&&:#{@_tubular_held},#{==:#{@_tubular_watching},}}" { set-option -gF @_tubular_watching "#{client_pid}" ; '"$delay"' }'
  tmux set-option -g @_tubular_refresh "$refresh"
  tmux set-hook -g 'after-refresh-client[8472]' "$refresh"
  # A delayed -C command belongs to its client's queue. If that client goes
  # away, reconcile now and hand the timer to a remaining client, if any.
  tmux set-hook -g 'client-detached[8472]' 'if-shell -F "#{==:#{L:#{?#{==:#{client_pid},#{@_tubular_watching}},1,}},}" { set-option -gu @_tubular_watching } ; run-shell -C "#{@_tubular_refresh}"'

  # Replace only Tubular's own hook slots, including pre-upgrade installs.
  for hook in pane-mode-changed window-layout-changed; do
    old=$(tmux show-hooks -g "$hook")
    if [[ $old == *"${hook}[0] set-option -g window-active-style "*'@_tubular_copy_pane_fg'* ]]; then
      tmux set-hook -gu "${hook}[0]"
    fi
    tmux set-hook -g "${hook}[8472]" "$repaint"
  done
  tmux set-option -g window-active-style '#{E:@_tubular_surface}'
  tmux run-shell -C '#{@_tubular_refresh}'
}
