import Foundation

/// Usernames Quick Install refuses: the installer, a base package or a common service already uses
/// them (the installation would fail later, or the user would share an account with a service).
enum QuickInstallReservedNames {
    /// Subiquity's own list (canonical/subiquity, file `reserved-usernames`, commit aff9ed0a7c8e),
    /// copied as is: Debian base-passwd users and groups, `admin`, and names common packages create.
    static let subiquity: Set<String> = [
        "root", "daemon", "bin", "sys", "sync", "games", "man", "lp", "mail", "news", "uucp", "proxy", "www-data",
        "backup", "list", "irc", "gnats", "nobody", "adm", "tty", "disk", "kmem", "dialout", "fax", "voice", "cdrom",
        "floppy", "tape", "sudo", "audio", "dip", "operator", "src", "shadow", "utmp", "video", "sasl", "plugdev",
        "staff", "users", "nogroup", "netplan", "ftn", "mysql", "tac-plus", "alias", "qmail", "qmaild", "qmails",
        "qmailr", "qmailq", "qmaill", "qmailp", "asterisk", "vpopmail", "vchkpw", "slurm", "hacluster", "haclient",
        "grsec-tpe", "grsec-sock-all", "grsec-sock-clt", "grsec-sock-srv", "grsec-proc", "ceph", "opensrf",
        "libvirt-qemu", "admin", "Debian-exim", "bind", "crontab", "cupsys", "dcc", "dhcp", "dictd", "dnsmasq",
        "dovecot", "fetchmail", "firebird", "ftp", "fuse", "gdm", "haldaemon", "hplilp", "identd", "input", "jwhois",
        "klog", "kvm", "lpadmin", "maas", "messagebus", "mythtv", "netdev", "powerdev", "radvd", "render", "saned",
        "sbuild", "scanner", "sgx", "slocate", "ssh", "sshd", "ssl-cert", "sslwrap", "statd", "syslog", "telnetd",
        "tftpd",
    ]

    /// Fedora's `setup` package (src.fedoraproject.org/rpms/setup, file `uidgid`, rawhide): the
    /// users and groups it creates itself.
    static let fedoraSetup: Set<String> = [
        "adm", "audio", "bin", "cdrom", "daemon", "dialout", "disk", "floppy", "ftp", "games", "halt", "kmem", "lock",
        "lp", "mail", "man", "mem", "nobody", "operator", "root", "shutdown", "sync", "sys", "tape", "tty", "users",
        "video", "wheel",
    ]

    /// System users a minimal Ubuntu or Fedora install adds from other packages.
    static let systemUsers: Set<String> = [
        "sshd", "polkitd", "dbus", "chrony", "tss", "rpc", "rpcuser", "avahi", "sssd", "unbound", "geoclue",
        "setroubleshoot", "clevis", "systemd-journal", "systemd-network", "systemd-resolve", "systemd-timesync",
        "systemd-coredump", "systemd-oom", "messagebus", "_apt", "uuidd", "landscape", "pollinate", "fwupd-refresh",
        "usbmux", "tcpdump", "lxd", "dnsmasq",
    ]

    static let all = Set(subiquity.union(fedoraSetup).union(systemUsers).map { $0.lowercased() })

    /// Whether `name` is reserved (any `systemd-` name too: systemd creates those as it needs them).
    static func contains(_ name: String) -> Bool {
        all.contains(name.lowercased()) || name.lowercased().hasPrefix("systemd-")
    }
}
