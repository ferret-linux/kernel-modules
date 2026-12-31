# ================================================================
#  wl — RPM spec
#  Built by wl/build.sh: Broadcom's STA blob, with RPM Fusion's patch
#  series and settings files (github.com/rpmfusion/wl-kmod and
#  github.com/rpmfusion/broadcom-wl).
#  kernel_version, kmod_version and blob are passed with --define.
#  Package names match what Terra's akmod produced.
# ================================================================

%global debug_package %{nil}
# Stripping after signing would drop the module signature.
%global __strip /bin/true

%define kmod_name       wl
%define kernel_mod_dir  /usr/lib/modules/%{kernel_version}/extra/%{kmod_name}

# ================================================================
#  kmod package — kernel module only
# ================================================================
Name:           kmod-%{kmod_name}-%{kernel_version}
Version:        %{kmod_version}
Release:        1%{?dist}
Summary:        Broadcom STA (wl) Wi-Fi kernel module for %{kernel_version}
License:        Redistributable, no modification permitted
URL:            https://www.broadcom.com/support/download-search?pg=Legacy+Products&pf=Legacy+Wireless
Source0:        %{kmod_name}-src.tar.gz
ExclusiveArch:  x86_64

BuildRequires:  kernel-devel
BuildRequires:  gcc
BuildRequires:  make
BuildRequires:  patch
BuildRequires:  elfutils-libelf-devel
BuildRequires:  systemd-rpm-macros

Requires:       kernel-uname-r = %{kernel_version}
Requires:       %{kmod_name}-kmod-common = %{version}
Provides:       %{kmod_name}-kmod = %{version}-%{release}
Provides:       kmod-%{kmod_name} = %{version}-%{release}

%description
Broadcom's IEEE 802.11a/b/g/n hybrid driver (wl) for BCM4311, BCM4312,
BCM4313, BCM4321, BCM4322, BCM43142, BCM43224, BCM43225, BCM43227,
BCM43228, BCM4331, BCM4360 and BCM4352 chips, built for kernel
%{kernel_version}.

Broadcom no longer supports this driver, and it has known CVEs:
https://www.cve.org/CVERecord/SearchResults?query=broadcom+wl+WiFi+driver

# ================================================================
#  common package — blacklist, initramfs and NetworkManager settings
# ================================================================
%package -n broadcom-wl
Summary:        Settings and documentation for the Broadcom wl driver
BuildArch:      noarch
Provides:       %{kmod_name}-kmod-common = %{version}

%description -n broadcom-wl
Blacklists the in-kernel drivers that claim the same chips (b43, bcma,
ssb, brcmsmac, ...), keeps them out of the initramfs, sets the
NetworkManager options wl needs, and carries Broadcom's license and
README.

# ================================================================
#  Prep / Build
# ================================================================
%prep
%setup -q -n %{kmod_name}-src
mkdir driver
tar -xzf %{blob} -C driver
# RPM Fusion's patches, in RPM Fusion's order (patches/series).
while read -r p; do
    echo "Applying ${p}"
    patch -d driver -p1 --fuzz=0 --no-backup-if-mismatch < "patches/${p}"
done < patches/series

%build
make -j%(nproc) -C /usr/src/kernels/%{kernel_version} M=${PWD}/driver modules

# ── sign module (keys pre-staged by build.sh into /tmp/reynard-sign/) ──
/usr/src/kernels/%{kernel_version}/scripts/sign-file sha256 \
    /tmp/reynard-sign/private_key.priv \
    /tmp/reynard-sign/public_key.der \
    driver/wl.ko

# ================================================================
#  Install
# ================================================================
%install
install -D -m 0644 driver/wl.ko %{buildroot}%{kernel_mod_dir}/wl.ko
install -D -m 0644 common/broadcom-wl-blacklist.conf %{buildroot}%{_modprobedir}/broadcom-wl-blacklist.conf
install -D -m 0644 common/20-wl.conf %{buildroot}%{_prefix}/lib/dracut/dracut.conf.d/20-wl.conf
install -D -m 0644 common/90-broadcom-wl.conf %{buildroot}%{_prefix}/lib/NetworkManager/conf.d/90-broadcom-wl.conf
install -D -m 0644 common/com.broadcom.wireless.hybrid.driver.metainfo.xml \
    %{buildroot}%{_metainfodir}/com.broadcom.wireless.hybrid.driver.metainfo.xml
cp -p driver/lib/LICENSE.txt common/fedora.readme .

%post
/usr/sbin/depmod -a %{kernel_version} || :

%postun
/usr/sbin/depmod -a %{kernel_version} || :

# ================================================================
#  Files
# ================================================================
%files
%dir %{kernel_mod_dir}
%{kernel_mod_dir}/wl.ko

%files -n broadcom-wl
%license LICENSE.txt
%doc fedora.readme
%{_modprobedir}/broadcom-wl-blacklist.conf
%{_prefix}/lib/dracut/dracut.conf.d/20-wl.conf
%{_prefix}/lib/NetworkManager/conf.d/90-broadcom-wl.conf
%{_metainfodir}/com.broadcom.wireless.hybrid.driver.metainfo.xml

%changelog
* %(date "+%a %b %d %Y") kernel-modules <reynard-linux> - %{kmod_version}-1
- Automated build by kernel-modules
- Kernel: %{kernel_version}
