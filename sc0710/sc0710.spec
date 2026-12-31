# ================================================================
#  sc0710 — RPM spec
#  Built by sc0710/build.sh from https://github.com/Nakildias/sc0710
#  kernel_version and kmod_version are passed with --define.
#  Package names, files and module-load settings match what Terra's
#  akmod produced, so images installing them need no change.
# ================================================================

%global debug_package %{nil}
# Stripping after signing would drop the module signatures.
%global __strip /bin/true

%define kmod_name       sc0710
%define kernel_mod_dir  /usr/lib/modules/%{kernel_version}/extra/%{kmod_name}

# ================================================================
#  kmod package — kernel modules only
# ================================================================
Name:           kmod-%{kmod_name}-%{kernel_version}
Version:        %{kmod_version}
Release:        1%{?dist}
Summary:        Elgato 4K60 Pro mk.2 / 4K Pro capture card kernel module for %{kernel_version}
License:        GPL-2.0-only
URL:            https://github.com/Nakildias/sc0710
Source0:        %{kmod_name}-src.tar.gz

BuildRequires:  kernel-devel
BuildRequires:  gcc
BuildRequires:  make

Requires:       kernel-uname-r = %{kernel_version}
Requires:       %{kmod_name}-kmod-common = %{version}
Provides:       %{kmod_name}-kmod = %{version}-%{release}
Provides:       kmod-%{kmod_name} = %{version}-%{release}

%description
sc0710: V4L2 and ALSA driver for Elgato 4K60 Pro mk.2 and 4K Pro
PCIe capture cards.
Built for kernel %{kernel_version}.

# ================================================================
#  common package — docs and settings
# ================================================================
%package -n %{kmod_name}
Summary:        Documentation for the sc0710 driver
BuildArch:      noarch
Provides:       %{kmod_name}-kmod-common = %{version}

%description -n %{kmod_name}
Documentation and license for the sc0710 driver.

# ================================================================
#  Prep / Build
# ================================================================
%prep
%setup -q -n %{kmod_name}-src

%build
# Upstream's make writes lib/sc0710-version.h, then builds in build/.
make KVERSION=%{kernel_version} KBUILD_DIR=/usr/src/kernels/%{kernel_version}

# ── sign modules (keys pre-staged by build.sh into /tmp/reynard-sign/) ──
for module in build/sc0710.ko; do
    /usr/src/kernels/%{kernel_version}/scripts/sign-file sha256 \
        /tmp/reynard-sign/private_key.priv \
        /tmp/reynard-sign/public_key.der \
        "${module}"
done

# ================================================================
#  Install
# ================================================================
%install
for module in build/sc0710.ko; do
    install -D -m 0644 "${module}" "%{buildroot}%{kernel_mod_dir}/$(basename "${module}")"
done

%post
/usr/sbin/depmod -a %{kernel_version} || :

%postun
/usr/sbin/depmod -a %{kernel_version} || :

# ================================================================
#  Files
# ================================================================
%files
%dir %{kernel_mod_dir}
%{kernel_mod_dir}/sc0710.ko

%files -n %{kmod_name}
%license LICENSE
%doc README.md


%changelog
* %(date "+%a %b %d %Y") kernel-modules <reynard-linux> - %{kmod_version}-1
- Automated build by kernel-modules
- Kernel: %{kernel_version}
