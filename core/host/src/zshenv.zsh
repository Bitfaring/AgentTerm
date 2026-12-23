# AgentTerm starts zsh with this in place of the user's own .zshenv, which it reads, so that the
# shell says the folder it is in before each prompt. Written again at every start of the host.
if (( ${+AGENTTERM_ZDOTDIR} )); then
  ZDOTDIR=$AGENTTERM_ZDOTDIR
else
  unset ZDOTDIR
fi
# What it says is only believed with this, so no program it runs is given it.
typeset -g __agentterm_mark=$AGENTTERM_MARK
unset AGENTTERM_ZDOTDIR AGENTTERM_MARK

if [[ -r ${ZDOTDIR:-$HOME}/.zshenv ]]; then
  source "${ZDOTDIR:-$HOME}/.zshenv"
fi

if [[ -o interactive && -n $__agentterm_mark ]]; then
  __agentterm_say_folder() {
    builtin printf '\e]7703;%s;%s\a' "$__agentterm_mark" "$PWD"
  }
  typeset -ga precmd_functions
  precmd_functions+=(__agentterm_say_folder)
fi
