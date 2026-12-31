# ================================================================
#  new-lg4ff — RPM spec
#  Built by new-lg4ff/build.sh from https://github.com/berarma/new-lg4ff
#  kernel_version and kmod_version are passed with --define.
#  Package names, files and module-load settings match what Terra's
#  akmod produced, so images installing them need no change.
# ================================================================

%global debug_package %{nil}
# Stripping after signing would drop the module signatures.
%global __strip /bin/true

%define kmod_name       new-lg4ff
%define kernel_mod_dir  /usr/lib/modules/%{kernel_version}/extra/%{kmod_name}

# ================================================================
#  kmod package — kernel modules only
# ================================================================
Name:           kmod-%{kmod_name}-%{kernel_version}
Version:        %{kmod_version}
Release:        1%{?dist}
Summary:        Logitech wheels force feedback kernel module for %{kernel_version}
License:        GPL-2.0-only
URL:            https://github.com/berarma/new-lg4ff
Source0:        %{kmod_name}-src.tar.gz

BuildRequires:  kernel-devel
BuildRequires:  gcc
BuildRequires:  make
BuildRequires:  systemd-rpm-macros

Requires:       kernel-uname-r = %{kernel_version}
Requires:       %{kmod_name}-kmod-common = %{version}
Provides:       %{kmod_name}-kmod = %{version}-%{release}
Provides:       kmod-%{kmod_name} = %{version}-%{release}

%description
new-lg4ff (hid-logitech-new): improved force feedback for Logitech
wheels such as the G25, G27, G29, G920 and G923.
Built for kernel %{kernel_version}.

# ================================================================
#  common package — docs and settings
# ================================================================
%package -n %{kmod_name}
Summary:        Documentation for the new-lg4ff Logitech wheel driver
BuildArch:      noarch
Provides:       %{kmod_name}-kmod-common = %{version}

%description -n %{kmod_name}
Documentation and license for the new-lg4ff Logitech wheel driver.

# ================================================================
#  akmod-modules package — load at boot
# ================================================================
%package -n %{kmod_name}-akmod-modules
Summary:        Load the new-lg4ff kernel modules at boot
BuildArch:      noarch
Requires:       %{kmod_name}-kmod = %{version}

%description -n %{kmod_name}-akmod-modules
modules-load.d entry that loads hid-logitech-new at boot.

# ================================================================
#  Prep / Build
# ================================================================
%prep
%setup -q -n %{kmod_name}-src

%build
make -j%(nproc) -C /usr/src/kernels/%{kernel_version} M=${PWD} modules

# ── sign modules (keys pre-staged by build.sh into /tmp/reynard-sign/) ──
for module in hid-logitech-new.ko; do
    /usr/src/kernels/%{kernel_version}/scripts/sign-file sha256 \
        /tmp/reynard-sign/private_key.priv \
        /tmp/reynard-sign/public_key.der \
        "${module}"
done

# ================================================================
#  Install
# ================================================================
%install
for module in hid-logitech-new.ko; do
    install -D -m 0644 "${module}" "%{buildroot}%{kernel_mod_dir}/$(basename "${module}")"
done
install -d %{buildroot}%{_modulesloaddir}
printf '%s\n' hid-logitech-new > %{buildroot}%{_modulesloaddir}/%{kmod_name}.conf

%post
/usr/sbin/depmod -a %{kernel_version} || :

%postun
/usr/sbin/depmod -a %{kernel_version} || :

# ================================================================
#  Files
# ================================================================
%files
%dir %{kernel_mod_dir}
%{kernel_mod_dir}/hid-logitech-new.ko

%files -n %{kmod_name}
%license LICENSE
%doc README.md

%files -n %{kmod_name}-akmod-modules
%{_modulesloaddir}/%{kmod_name}.conf

%changelog
* %(date "+%a %b %d %Y") kernel-modules <reynard-linux> - %{kmod_version}-1
- Automated build by kernel-modules
- Kernel: %{kernel_version}
