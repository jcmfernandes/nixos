{
  # The receiving end of agent forwarding: keeps shells on a host you ssh
  # *into* pointed at a live forwarded agent. Belongs on every such host,
  # headless or not -- unlike homeModules.yubikey-ssh, which is about the
  # machine physically holding the YubiKey.
  flake.homeModules.ssh-agent-forwarding = {
    # A tmux/zellij pane's shell keeps the SSH_AUTH_SOCK of the connection that
    # spawned it; once that connection drops, the path is dead and a
    # reattach can't fix it. So shells inside a multiplexer use a stable link
    # instead and, before each command, repoint it at a forwarded socket that
    # is still alive. Not elsewhere: a direct login shell's own socket lives
    # exactly as long as the shell does.
    #
    # Repointed only once dead, not on every login as ~/.ssh/rc could: the
    # link would then track the newest connection and die with it while older
    # ones live on -- including a seconds-long git/rsync one.
    #
    # Alive means it accepts a connection, not that the file exists: sshd can
    # leave the socket of a dead connection behind.
    #
    # OpenSSH 10.1+ creates forwarded sockets as ~/.ssh/agent/s.*.sshd.*;
    # older servers used /tmp/ssh-*/agent.*. Search both. N: no error when
    # nothing matches; =: sockets only; U: owned by this user; om: newest
    # first, so the most recent live session wins.
    programs.zsh.initContent = ''
      if { [ -n "$TMUX" ] || [ -n "$ZELLIJ" ]; } && [ -n "$SSH_CONNECTION" ]; then
        export SSH_AUTH_SOCK="$HOME/.ssh/agent.sock"
        zmodload zsh/net/socket
        _agent_alive() {
          zsocket "$1" 2>/dev/null || return
          exec {REPLY}>&-
        }
        _repair_agent_link() {
          _agent_alive "$SSH_AUTH_SOCK" && return
          local s
          for s in $HOME/.ssh/agent/s.*(N=Uom) /tmp/ssh-*/agent.*(N=Uom); do
            _agent_alive "$s" || continue
            ln -sfn "$s" "$SSH_AUTH_SOCK"
            return
          done
        }
        autoload -Uz add-zsh-hook
        add-zsh-hook preexec _repair_agent_link
      fi
    '';
  };
}
