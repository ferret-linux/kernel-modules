# ================================================================
#  zenergy — RPM spec
#  Built by zenergy/build.sh from https://github.com/BoukeHaarsma23/zenergy
#  kernel_version and kmod_version are passed with --define.
#  Package names, files and module-load settings match what Terra's
#  akmod produced, so images installing them need no change.
# ================================================================

%global debug_package %{nil}
# Stripping after signing would drop the module signatures.
%global __strip /bin/true

%define kmod_name       zenergy
%define kernel_mod_dir  /usr/lib/modules/%{kernel_version}/extra/%{kmod_name}

# ================================================================
#  kmod package — kernel modules only
# ================================================================
Name:           kmod-%{kmod_name}-%{kernel_version}
Version:        %{kmod_version}
Release:        1%{?dist}
Summary:        AMD Zen RAPL energy counters kernel module for %{kernel_version}
License:        GPL-2.0-only
URL:            https://github.com/BoukeHaarsma23/zenergy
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
zenergy: exposes the energy counters AMD Zen CPUs report through the
RAPL MSRs via hwmon, readable by non-root users.
Built for kernel %{kernel_version}.

# ================================================================
#  common package — docs and settings
# ================================================================
%package -n %{kmod_name}
Summary:        Documentation for the zenergy driver
BuildArch:      noarch
Provides:       %{kmod_name}-kmod-common = %{version}

%description -n %{kmod_name}
Documentation and license for the zenergy driver.

# ================================================================
#  akmod-modules package — load at boot
# ================================================================
%package -n %{kmod_name}-akmod-modules
Summary:        Load the zenergy kernel modules at boot
BuildArch:      noarch
Requires:       %{kmod_name}-kmod = %{version}

%description -n %{kmod_name}-akmod-modules
modules-load.d entry that loads zenergy at boot.

# ================================================================
#  Prep / Build
# ================================================================
%prep
%setup -q -n %{kmod_name}-src

%build
export CONFIG_SENSOR_zenergy=m
make -j%(nproc) -C /usr/src/kernels/%{kernel_version} M=${PWD} modules

# ── sign modules (keys pre-staged by build.sh into /tmp/reynard-sign/) ──
for module in zenergy.ko; do
    /usr/src/kernels/%{kernel_version}/scripts/sign-file sha256 \
        /tmp/reynard-sign/private_key.priv \
        /tmp/reynard-sign/public_key.der \
        "${module}"
done

# ================================================================
#  Install
# ================================================================
%install
for module in zenergy.ko; do
    install -D -m 0644 "${module}" "%{buildroot}%{kernel_mod_dir}/$(basename "${module}")"
done
install -d %{buildroot}%{_modulesloaddir}
printf '%s\n' zenergy > %{buildroot}%{_modulesloaddir}/%{kmod_name}.conf

%post
/usr/sbin/depmod -a %{kernel_version} || :

%postun
/usr/sbin/depmod -a %{kernel_version} || :

# ================================================================
#  Files
# ================================================================
%files
%dir %{kernel_mod_dir}
%{kernel_mod_dir}/zenergy.ko

%files -n %{kmod_name}
%license LICENSE
%doc README.md

%files -n %{kmod_name}-akmod-modules
%{_modulesloaddir}/%{kmod_name}.conf

%changelog
* %(date "+%a %b %d %Y") kernel-modules <reynard-linux> - %{kmod_version}-1
- Automated build by kernel-modules
- Kernel: %{kernel_version}
