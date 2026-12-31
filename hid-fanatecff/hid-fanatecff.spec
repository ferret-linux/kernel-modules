# ================================================================
#  hid-fanatecff — RPM spec
#  Built from upstream release tags of github.com/gotzl/hid-fanatecff.
#  Package names match the ones Terra's akmod produced, so images that
#  install kmod-hid-fanatecff-<kernel> and hid-fanatecff keep working.
# ================================================================

# ── Disable debug package ─────────────────────────────────────
%global debug_package %{nil}
%global __strip /bin/true

%define kmod_name       hid-fanatecff
%define kernel_mod_dir  /usr/lib/modules/%{kernel_version}/extra/%{kmod_name}

# ================================================================
#  kmod package — kernel module only
# ================================================================
Name:           kmod-%{kmod_name}-%{kernel_version}
Version:        %{kmod_version}
Release:        1%{?dist}
Summary:        Fanatec force feedback kernel module for %{kernel_version}
License:        GPL-2.0-only
URL:            https://github.com/gotzl/hid-fanatecff
Source0:        %{kmod_name}-%{kmod_version}.tar.gz

BuildRequires:  kernel-devel
BuildRequires:  gcc
BuildRequires:  make
BuildRequires:  systemd-rpm-macros

Requires:       kernel
Requires:       %{kmod_name}-kmod-common = %{version}
Provides:       %{kmod_name}-kmod = %{version}-%{release}
Provides:       kmod-%{kmod_name} = %{version}-%{release}

%description
Linux kernel driver (hid-fanatec) for Fanatec wheels and pedals with
force feedback support, built for kernel %{kernel_version}.

# ================================================================
#  common subpackage — udev rules
# ================================================================
%package -n %{kmod_name}
Summary:        udev rules for the Fanatec force feedback driver
BuildArch:      noarch
Provides:       %{kmod_name}-kmod-common = %{version}

%description -n %{kmod_name}
udev rules that give users access to Fanatec wheel settings exposed
by the hid-fanatec kernel module.

# ================================================================
#  akmod-modules subpackage — load at boot
# ================================================================
%package -n %{kmod_name}-akmod-modules
Summary:        Load the Fanatec force feedback module at boot
BuildArch:      noarch
Requires:       %{kmod_name}-kmod = %{version}

%description -n %{kmod_name}-akmod-modules
modules-load.d entry that loads hid-fanatec at boot.

# ================================================================
#  Prep / Build
# ================================================================
%prep
%setup -q -n %{kmod_name}-%{kmod_version}

%build
make -j%(nproc) -C /usr/src/kernels/%{kernel_version} M=${PWD} modules

# ── sign module (keys pre-staged by build.sh into /tmp/reynard-sign/) ──
/usr/src/kernels/%{kernel_version}/scripts/sign-file sha256 \
    /tmp/reynard-sign/private_key.priv \
    /tmp/reynard-sign/public_key.der \
    hid-fanatec.ko

# ================================================================
#  Install
# ================================================================
%install
install -D -m 0644 hid-fanatec.ko %{buildroot}%{kernel_mod_dir}/hid-fanatec.ko
install -D -m 0644 71-fanatec.rules %{buildroot}%{_udevrulesdir}/71-fanatec.rules
install -d %{buildroot}%{_modulesloaddir}
echo "hid-fanatec" > %{buildroot}%{_modulesloaddir}/%{kmod_name}.conf

%post
/usr/sbin/depmod -a %{kernel_version} || :

%postun
/usr/sbin/depmod -a %{kernel_version} || :

# ================================================================
#  Files
# ================================================================
%files
%{kernel_mod_dir}/hid-fanatec.ko

%files -n %{kmod_name}
%license LICENSE
%doc README.md
%{_udevrulesdir}/71-fanatec.rules

%files -n %{kmod_name}-akmod-modules
%{_modulesloaddir}/%{kmod_name}.conf

# ================================================================
#  Changelog
# ================================================================
%changelog
* %(date "+%a %b %d %Y") kernel-modules <reynard-linux> - %{kmod_version}-1
- Automated build by kernel-modules
- Kernel: %{kernel_version}
