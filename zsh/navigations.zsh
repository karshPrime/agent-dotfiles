
#- NAVIGATE --------------------------------------------------------------------
#- file processing and navigation ----------------------------------------------

# Faaster Navigate -------------------------------------------------------------

cdir() {
    mkdir -p -- "$1" && cd -- "$1"
}

count() {
    ls -- "${1:-.}" | wc -l | tr -d ' '
}

# Picks a subdirectory of the current one with fzf
_cd_pick() {
    local layout=(--height=40% --preview-window=right:50%:wrap)
    (( COLUMNS < 150 )) && layout=(--height=85% --preview-window=down:70%:wrap)

    find -L . -maxdepth 1 -mindepth 1 \( -type d -o -type l \) -not -path '*/.*' |
        grep -o -E "[^/]*$" |
        sort |
        fzf --border=rounded $layout \
            --preview="eza -T --color=always --icons=always -L 1 {}"
}

# Jumps to stack entry N and moves it to the top, keeping the rest in order
_cd_stack() {
    local n=$1
    (( n == 0 )) && return 0
    if (( n > $#dirstack )); then
        print -u2 "cd: no such entry in dir stack"
        return 1
    fi

    local target=$dirstack[n]
    dirstack[n]=()
    builtin cd -- "$target"
}

# Bare cd opens the picker, cd -N jumps through the stack, the rest is builtin cd
cd() {
    if (( $# == 0 )); then
        local pick
        pick=$(_cd_pick) && [[ -n $pick ]] && builtin cd -- "$pick"
    elif [[ $# == 1 && $1 == -<-> ]]; then
        _cd_stack ${1#-}
    else
        builtin cd "$@"
    fi
}

# A git alias runs in a child process and cannot cd, so the script prints the path instead
gw() {
    local dir
    dir=$("$GISTS/git_fuzzy.sh" worktree_switch "$@") && [[ -n $dir ]] && cd -- "$dir"
}

alias conf="cd $DOTFILES"
