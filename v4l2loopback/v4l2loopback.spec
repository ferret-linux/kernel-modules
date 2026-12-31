# ================================================================
#  v4l2loopback — RPM spec
#  Built by v4l2loopback/build.sh from https://github.com/v4l2loopback/v4l2loopback
#  kernel_version and kmod_version are passed with --define.
#  Package names, files and module-load settings match what Terra's
#  akmod produced, so images installing them need no change.
# ================================================================

%global debug_package %{nil}
# Stripping after signing would drop the module signatures.
%global __strip /bin/true

%define kmod_name       v4l2loopback
%define kernel_mod_dir  /usr/lib/modules/%{kernel_version}/extra/%{kmod_name}

# ================================================================
#  kmod package — kernel modules only
# ================================================================
Name:           kmod-%{kmod_name}-%{kernel_version}
Version:        %{kmod_version}
Release:        1%{?dist}
Summary:        Virtual video devices kernel module for %{kernel_version}
License:        GPL-2.0-or-later
URL:            https://github.com/v4l2loopback/v4l2loopback
Source0:        %{kmod_name}-src.tar.gz

BuildRequires:  kernel-devel
BuildRequires:  gcc
BuildRequires:  make
BuildRequires:  systemd-rpm-macros
BuildRequires:  help2man

Requires:       kernel-uname-r = %{kernel_version}
Requires:       %{kmod_name}-kmod-common = %{version}
Provides:       %{kmod_name}-kmod = %{version}-%{release}
Provides:       kmod-%{kmod_name} = %{version}-%{release}

%description
v4l2loopback: creates virtual video devices that applications can
write to and read from, such as the OBS virtual camera.
Built for kernel %{kernel_version}.

# ================================================================
#  common package — docs and settings
# ================================================================
%package -n %{kmod_name}
Summary:        v4l2loopback-ctl, documentation and module options
Provides:       %{kmod_name}-kmod-common = %{version}
Provides:       %{kmod_name}-utils = %{version}-%{release}

%description -n %{kmod_name}
v4l2loopback-ctl to manage loopback devices, its man page, and the
default module options (one exclusive-caps device named OBS Virtual Camera).

# ================================================================
#  akmod-modules package — load at boot
# ================================================================
%package -n %{kmod_name}-akmod-modules
Summary:        Load the v4l2loopback kernel modules at boot
BuildArch:      noarch
Requires:       %{kmod_name}-kmod = %{version}

%description -n %{kmod_name}-akmod-modules
modules-load.d entry that loads v4l2loopback at boot.

# ================================================================
#  Prep / Build
# ================================================================
%prep
%setup -q -n %{kmod_name}-src

%build
make -j%(nproc) -C /usr/src/kernels/%{kernel_version} M=${PWD} modules
make utils %{?_smp_mflags} CFLAGS="%{optflags}" LDFLAGS="%{build_ldflags}"
make man/v4l2loopback-ctl.1

# ── sign modules (keys pre-staged by build.sh into /tmp/reynard-sign/) ──
for module in v4l2loopback.ko; do
    /usr/src/kernels/%{kernel_version}/scripts/sign-file sha256 \
        /tmp/reynard-sign/private_key.priv \
        /tmp/reynard-sign/public_key.der \
        "${module}"
done

# ================================================================
#  Install
# ================================================================
%install
for module in v4l2loopback.ko; do
    install -D -m 0644 "${module}" "%{buildroot}%{kernel_mod_dir}/$(basename "${module}")"
done
install -d %{buildroot}%{_modulesloaddir}
printf '%s\n' v4l2loopback > %{buildroot}%{_modulesloaddir}/%{kmod_name}.conf
make install-utils install-man DESTDIR=%{buildroot} PREFIX=%{_prefix}
install -d %{buildroot}%{_modprobedir}
echo 'options v4l2loopback exclusive_caps=1 card_label="OBS Virtual Camera"' \
    > %{buildroot}%{_modprobedir}/98-v4l2loopback.conf

%post
/usr/sbin/depmod -a %{kernel_version} || :

%postun
/usr/sbin/depmod -a %{kernel_version} || :

# ================================================================
#  Files
# ================================================================
%files
%dir %{kernel_mod_dir}
%{kernel_mod_dir}/v4l2loopback.ko

%files -n %{kmod_name}
%license COPYING
%doc AUTHORS NEWS README.md
%{_bindir}/v4l2loopback-ctl
%{_mandir}/man1/v4l2loopback-ctl.1*
%{_modprobedir}/98-v4l2loopback.conf

%files -n %{kmod_name}-akmod-modules
%{_modulesloaddir}/%{kmod_name}.conf

%changelog
* %(date "+%a %b %d %Y") kernel-modules <reynard-linux> - %{kmod_version}-1
- Automated build by kernel-modules
- Kernel: %{kernel_version}
