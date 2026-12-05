%global debug_package %{nil}
%global __os_install_post %{nil}
Name: ackwrap
Version: %{ackwrap_version}
Release: 1
Summary: Ackwrap proxy management service and desktop control panel
License: MIT
URL: https://github.com/ackwrap/ackrun
BuildArch: x86_64
Requires: systemd

%description
Installs the embedded sing-box backend as a local system service.

%install
mkdir -p "%{buildroot}"
cp -a "%{ackwrap_payload}/." "%{buildroot}/"

%post
if [ "$1" -eq 1 ]; then
  systemctl enable ackwrap.service || exit $?
  if [ -d /run/systemd/system ]; then
    systemctl daemon-reload && systemctl start ackwrap.service
  fi
fi

%preun
if [ "$1" -eq 0 ]; then
  if [ -d /run/systemd/system ]; then
    systemctl stop ackwrap.service || exit $?
  fi
  systemctl disable ackwrap.service
fi

%postun
if [ -d /run/systemd/system ]; then
  systemctl daemon-reload || exit $?
  if [ "$1" -ge 1 ]; then
    systemctl try-restart ackwrap.service
  fi
fi

%files
/usr/bin/ackwrap
/usr/lib/ackwrap/
/usr/lib/systemd/system/ackwrap.service
/usr/share/applications/com.ackwrap.ackwrap_desktop.desktop
/usr/share/doc/ackwrap/
/usr/share/pixmaps/com.ackwrap.ackwrap_desktop.png
