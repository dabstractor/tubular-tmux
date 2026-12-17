#!/usr/bin/env bash
# Sourced by tubular.tmux. Only tmux commands run on keypress or timeout.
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
