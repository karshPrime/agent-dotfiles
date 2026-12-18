# ---------------------------------------------------------------------------------------------
# Zenith
#
# Keeps the prompt on the top row of the terminal. Commands are typed at the top and their
# output appears underneath, so the newest output always sits directly below the prompt.
#
# While typing, the screen reads top to bottom as:
#   the prompt, every line of it, with the command being typed
#   a rule naming the last command, how it exited and how long it took
#   that command's output, or the end of it when it was longer than the screen
#
# Scrollback stays a plain transcript. Before each command runs, the last one is pushed up
# into it as its prompt line, its output and its rule, in that order.
#
# Commands:
#   zenith on|off|toggle
#     Switch the layout on or off for this shell.
#
# Settings:
#   zstyle ':zenith:' pin-running yes
#     Keep the prompt pinned while a command runs too. Output longer than the screen then
#     scrolls away under it and never reaches scrollback, so this is off by default.
#
# It reads $PROMPT after the precmd hooks that set it, so any prompt works, multi-line
# ones included.
# ---------------------------------------------------------------------------------------------

[[ -o interactive && -t 0 && -t 1 && $TERM != dumb ]] || return 0
zmodload zsh/datetime || return 0
autoload -Uz add-zle-hook-widget

typeset -gi _zenith_on=0 _zenith_fits=0 _zenith_ran=0 _zenith_lift=0 _zenith_accept=0
typeset -gi _zenith_k=1 _zenith_end=0 _zenith_head=0 _zenith_headed=0 _zenith_col=1
typeset -g  _zenith_raw _zenith_set _zenith_top _zenith_line _zenith_info
typeset -g  _zenith_header _zenith_rule _zenith_cmd
typeset -gF _zenith_start


# measuring ----------------------------------------------------------------------------------

# $1 as it shows on screen, with escape sequences left out
_zenith_plain() {
    setopt localoptions extendedglob
    REPLY=${(S)1//$'\e'\[[0-9;?]#[@-~]/}
    REPLY=${(S)REPLY//$'\e'\]*$'\a'/}
}

# Rows $1 fills once printed; each line wraps on its own
_zenith_rows() {
    _zenith_plain $1
    local line
    local -i rows=0 w
    for line in "${(@ps:\n:)REPLY}"; do
        w=${(m)#line}
        (( rows += w ? (w + COLUMNS - 1) / COLUMNS : 1 ))
    done
    REPLY=$rows
}

# Splits the user's prompt into the rows drawn above the input line and the input line itself
_zenith_render() {
    [[ $PROMPT == "$_zenith_set" ]] || _zenith_raw=$PROMPT
    local -a lines=("${(@ps:\n:)_zenith_raw}")
    _zenith_set=$lines[-1]
    PROMPT=$_zenith_set
    lines[-1]=()

    # The blank line a prompt keeps between itself and earlier output has no place on the top row
    while (( $#lines )) && [[ -z ${(%)lines[1]} ]]; do
        lines[1]=()
    done

    _zenith_line=${(%)_zenith_set}$'\e[0m'
    _zenith_info=
    (( $#lines )) && _zenith_info=${(%)${(pj:\n:)lines}}$'\e[0m'
    _zenith_top=${_zenith_info:+${_zenith_info//$'\n'/$'\e[K\r\n'}$'\e[K\r\n'}$_zenith_line$'\e[K'

    REPLY=0
    [[ -n $_zenith_info ]] && _zenith_rows $_zenith_info
    (( REPLY++ ))
}

# The cursor's row and column, from the terminal itself; keys typed ahead go back to the editor
_zenith_cursor() {
    setopt localoptions extendedglob
    local reply ahead
    print -n $'\e[6n' > $TTY
    read -rs -d R -t 1 reply < $TTY || return 1
    [[ $reply == (#b)(*)$'\e['(<->)';'(<->) ]] || return 1
    ahead=$match[1]
    REPLY=$match[2] _zenith_col=$match[3]

    if [[ $ahead == *[$'\r\n']* ]]; then
        ahead=${ahead%%[$'\r\n']*}
        _zenith_accept=1
    fi
    [[ -n $ahead ]] && print -zr -- "$ahead"
    return 0
}


# drawing ------------------------------------------------------------------------------------

_zenith_took() {
    local -i ms=$(( $1 * 1000 )) s=$(( $1 ))
    if (( ms < 1000 )); then
        REPLY=${ms}ms
    elif (( s < 60 )); then
        REPLY=$(( s )).$(( ms / 100 % 10 ))s
    elif (( s < 3600 )); then
        REPLY=$(( s / 60 ))m${(l:2::0:)$(( s % 60 ))}s
    else
        REPLY=$(( s / 3600 ))h${(l:2::0:)$(( s / 60 % 60 ))}m
    fi
}

# The rule under the prompt: command and outcome on the left, time taken and finish time on the right
_zenith_draw_rule() {
    local -i st=$1
    local mark colour=$'\e[31m' grey=$'\e[90m' reset=$'\e[0m'
    if (( st == 0 )); then
        mark=✓ colour=$'\e[32m'
    elif (( st > 128 && st - 128 < $#signals )); then
        mark="✗ ${signals[st - 127]}"
    else
        mark="✗ $st"
    fi

    _zenith_took $(( EPOCHREALTIME - _zenith_start ))
    local clock='%D{%H:%M}'
    local right=" $REPLY · ${(%)clock} ──"
    local cmd=${(V)${_zenith_cmd%%$'\n'*}}
    [[ $_zenith_cmd == *$'\n'* ]] && cmd+=' …'

    # "── mark cmd ─…─ right": the command gives way first when the row is short
    local -i room=$(( COLUMNS - ${(m)#mark} - ${(m)#right} - 7 ))
    (( room < 1 )) && cmd= room=1
    (( ${(m)#cmd} > room )) && cmd=${(mr:room-1:)cmd}…
    local -i fill=$(( room - ${(m)#cmd} + 1 ))

    _zenith_rule="${grey}── ${colour}${mark}${reset} ${cmd} ${grey}${(pl:fill::─:)}${right}${reset}"
}


# layout -------------------------------------------------------------------------------------

# Pushes the last command's rows into scrollback as a transcript entry, leaving the top x rows out
_zenith_push() {
    local -i x=$1 c
    (( c = _zenith_end > x ? _zenith_end - x : 0 ))
    local out=$'\e[1;1H\e['$x'M'

    if (( _zenith_headed )); then
        out+=$'\e['$_zenith_head'L'$_zenith_header
        (( c += _zenith_head ))
    fi
    if [[ -n $_zenith_rule ]]; then
        out+=$'\e['$(( c + 1 ))';1H'$_zenith_rule$'\e[K'
        (( c++ ))
    fi
    (( c > LINES )) && c=LINES
    (( c )) && out+=$'\e['$LINES';1H'${(pl:c::\n:)}
    print -rn -- $out$'\e[1;1H\e[J'
    _zenith_end=0 _zenith_headed=0 _zenith_rule=
}

# After a command: puts its output under where the prompt goes, pushing what doesn't fit into scrollback
_zenith_settle() {
    local -i k=$1 row=$2 h=_zenith_head n room s
    local -i end=$(( _zenith_col > 1 ? row : row - 1 ))
    local out

    # At the bottom the header may have scrolled away, and above it the screen was cleared
    (( row >= LINES || end < h )) && h=0
    room=$(( LINES - 2 - k ))
    n=$(( end - h ))

    if (( h && n <= room )); then
        out=$'\e[1;1H\e['$h'M'
        _zenith_headed=1
    else
        # The header goes up with the output's first lines, so scrollback keeps them in order
        n=$end
        _zenith_headed=0
        s=$(( n - room ))
        (( s > 0 )) && out=$'\e['$LINES';1H'${(pl:s::\n:)} n=room
    fi
    print -rn -- $out$'\e[1;1H\e['$(( k + 1 ))'L'
    _zenith_end=$(( k + 1 + n ))
}

# Moves the rows under the prompt when the prompt grows or shrinks without a command running
_zenith_reflow() {
    local -i k=$1 d=$(( $1 - _zenith_k ))
    (( d > 0 )) && print -rn -- $'\e[1;1H\e['$d'L'
    (( d < 0 )) && print -rn -- $'\e[1;1H\e['$(( -d ))'M'
    (( _zenith_end += d, _zenith_end = _zenith_end > LINES - 1 ? LINES - 1 : _zenith_end ))
}

# Draws the prompt rows at the top, where zle carries on editing; zle has just drawn on the bottom row
_zenith_raise() {
    local buf=$BUFFER
    local -i cur=$CURSOR
    if [[ -n $buf ]]; then
        BUFFER=
        zle -R
    fi
    print -rn -- $'\r\e[2K\e[1;1H'$_zenith_top
    if [[ -n $buf ]]; then
        BUFFER=$buf CURSOR=$cur
        zle -R
    fi
}

# zle can only be moved while everything it draws fits on one row
_zenith_one_row() {
    [[ $BUFFER$POSTDISPLAY != *$'\n'* ]] || return 1
    _zenith_rows "$_zenith_line"
    (( REPLY == 1 )) || return 1
    _zenith_rows "${_zenith_line}${BUFFER}${POSTDISPLAY}"
    (( REPLY == 1 ))
}


# hooks --------------------------------------------------------------------------------------

_zenith_preexec() {
    (( _zenith_on )) || return
    _zenith_start=$EPOCHREALTIME _zenith_cmd=$1 _zenith_ran=1

    if (( ! _zenith_fits )); then
        _zenith_head=0 _zenith_headed=0 _zenith_rule= _zenith_end=0
        return
    fi

    # zle wraps the typed command below the input line, possibly over the rule and output
    _zenith_rows "${_zenith_line}$1"
    local -i typed=$(( _zenith_k - 1 + REPLY ))
    _zenith_push $(( typed > _zenith_k + 1 ? typed : _zenith_k + 1 ))

    _zenith_header=${_zenith_info:+${_zenith_info//$'\n'/$'\e[K\r\n'}$'\e[K\r\n'}$_zenith_line${1//$'\n'/$'\e[K\r\n'}$'\e[0m\e[K\r\n'
    _zenith_rows $_zenith_line$1
    _zenith_head=$REPLY
    if [[ -n $_zenith_info ]]; then
        _zenith_rows $_zenith_info
        (( _zenith_head += REPLY ))
    fi
    print -rn -- $_zenith_header

    zstyle -t ':zenith:' pin-running &&
        print -rn -- $'\e['$(( _zenith_head + 1 ))';'$LINES$'r\e['$(( _zenith_head + 1 ))';1H'
}

_zenith_precmd() {
    local -i st=$?
    (( _zenith_on )) || return
    _zenith_take_completion

    _zenith_render
    local -i k=$REPLY
    _zenith_fits=$(( LINES - 2 - k >= 1 ))

    if (( _zenith_ran )); then
        _zenith_ran=0
        if ! _zenith_cursor; then
            zenith off
            print -u2 'zenith: the terminal did not report the cursor position, so the layout is off'
            return
        fi
        zstyle -t ':zenith:' pin-running && print -rn -- $'\e[r'
        (( _zenith_fits )) || return
        _zenith_settle $k $REPLY
        if [[ -n $_zenith_cmd ]]; then
            _zenith_draw_rule $st
        else
            _zenith_rule=
        fi
    else
        (( _zenith_fits )) || return
        _zenith_reflow $k
    fi
    _zenith_k=$k

    print -rn -- $'\e['$(( k + 1 ))';1H'$_zenith_rule$'\e[0m\e[K\e['$LINES';1H'
    _zenith_lift=1
}

_zenith_line_init() {
    (( _zenith_lift )) || return
    _zenith_lift=0
    _zenith_raise
    if (( _zenith_accept )); then
        _zenith_accept=0
        zle accept-line
    fi
}


# widgets ------------------------------------------------------------------------------------

# A full redraw clears everything under the prompt, so it happens on the bottom row instead
_zenith_reset_prompt() {
    if (( ! _zenith_on || ! _zenith_fits )) || ! _zenith_one_row; then
        zle .reset-prompt
        return
    fi
    _zenith_render
    print -rn -- $'\e[999B'
    zle .reset-prompt
    zle -R
    _zenith_raise
}

# Ctrl-L puts the output into scrollback rather than throwing it away
_zenith_clear_screen() {
    if (( ! _zenith_on || ! _zenith_fits )) || ! _zenith_one_row; then
        zle .clear-screen
        return
    fi
    local buf=$BUFFER
    local -i cur=$CURSOR
    BUFFER=
    zle -R

    _zenith_push $(( _zenith_k + 1 ))
    _zenith_plain $_zenith_line
    print -rn -- $'\e['$LINES';'$(( ${(m)#REPLY} + 1 ))'H'
    zle .reset-prompt
    zle -R
    _zenith_raise

    BUFFER=$buf CURSOR=$cur
    zle -R
}

# A completion list is drawn over the output and cleared with it, so the output goes to scrollback first
_zenith_before_list() {
    [[ -n $compstate[list] ]] && (( compstate[nmatches] > 1 )) || return
    (( _zenith_end > _zenith_k + 1 || _zenith_headed )) || return
    _zenith_one_row || return

    # zle still has the line as it was before completing, so it is put back exactly where zle left it
    print -rn -- $'\e7'
    _zenith_push $(( _zenith_k + 1 ))
    print -rn -- $_zenith_top$BUFFER$'\e8'
}

# compsys empties comppostfuncs after every completion, so each one queues the hook again
_zenith_main_complete() {
    (( _zenith_on && _zenith_fits )) && comppostfuncs+=(_zenith_before_list)
    _main_complete "$@"
}

# compinit defines the completion widgets, often after this file, so they are taken over once it has
_zenith_take_completion() {
    local w
    for w in complete-word expand-or-complete expand-or-complete-prefix list-choices \
        menu-complete menu-expand-or-complete reverse-menu-complete; do
        [[ $widgets[$w] == completion:.$w:_main_complete ]] && zle -C $w .$w _zenith_main_complete
    done
}


# switch -------------------------------------------------------------------------------------

zenith() {
    case $1 in
        on)
            (( _zenith_on )) && return
            _zenith_on=1 _zenith_ran=1 _zenith_cmd= _zenith_head=0 _zenith_headed=0 _zenith_rule=
            ;;
        off)
            (( _zenith_on )) || return
            _zenith_on=0 _zenith_lift=0
            # Drops a pin-running scroll region without moving the cursor
            print -rn -- $'\e7\e[r\e8'
            [[ $PROMPT == "$_zenith_set" ]] && PROMPT=$_zenith_raw
            ;;
        toggle)
            (( _zenith_on )) && zenith off || zenith on
            ;;
        *)
            print -u2 'usage: zenith on|off|toggle'
            return 1
            ;;
    esac
}

zle -N reset-prompt _zenith_reset_prompt
zle -N clear-screen _zenith_clear_screen
zle -N _zenith_line_init
add-zle-hook-widget line-init _zenith_line_init
preexec_functions=(${preexec_functions:#_zenith_preexec} _zenith_preexec)
precmd_functions=(${precmd_functions:#_zenith_precmd} _zenith_precmd)
zenith on
