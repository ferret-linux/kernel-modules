# ================================================================
#  kvmfr + looking-glass-client — RPM spec
#  Built by kvmfr/build.sh from the latest gnif/LookingGlass release.
#  kernel_version and kmod_version are passed with --define.
# ================================================================

%global debug_package %{nil}
# Stripping after signing would drop the module signature.
%global __strip /bin/true

Name:           kmod-kvmfr-%{kernel_version}
Version:        %{kmod_version}
Release:        1%{?dist}
Summary:        KVM framebuffer relay kernel module for Looking Glass, built for %{kernel_version}
License:        GPL-2.0-or-later
URL:            https://github.com/gnif/LookingGlass
Source0:        looking-glass-%{kmod_version}.tar.gz

BuildRequires:  kernel-devel
BuildRequires:  gcc
BuildRequires:  gcc-c++
BuildRequires:  make
BuildRequires:  cmake

Requires:       kernel
Requires:       kvmfr-kmod-common = %{kmod_version}

%description
KVM framebuffer relay (kvmfr) kernel module, built from the module/
source of the upstream Looking Glass project, for kernel %{kernel_version}.
Provides /dev/kvmfrN for use with the Looking Glass client.

%package -n kvmfr-kmod-common
Summary:        Looking Glass kvmfr module-load configuration

%description -n kvmfr-kmod-common
Loads the kvmfr kernel module at boot via modules-load.d, so it does
not need to be loaded manually with modprobe.

%package -n looking-glass-client
Summary:        Looking Glass client: view a GPU-passthrough VM at low latency
Recommends:     dejavu-sans-fonts

%description -n looking-glass-client
The Looking Glass client, built from the same upstream release as the
kvmfr module. It shows the display of a VM running the Looking Glass
host of the same version.

%prep
%setup -q -n looking-glass-%{kmod_version}
find module -type f -name '*.c' -exec sed -i "s/#VERSION#/%{kmod_version}/" {} \+

%build
# ── kvmfr module ──────────────────────────────────────────────
make -j%(nproc) -C /usr/src/kernels/%{kernel_version} M=${PWD}/module modules
/usr/src/kernels/%{kernel_version}/scripts/sign-file sha256 \
    /tmp/reynard-sign/private_key.priv \
    /tmp/reynard-sign/public_key.der \
    module/kvmfr.ko

# ── client ────────────────────────────────────────────────────
cmake -S client -B client/build \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX=%{_prefix} \
    -DENABLE_LIBDECOR=ON
cmake --build client/build -j%(nproc)

%install
install -D -m 0644 module/kvmfr.ko \
    %{buildroot}/usr/lib/modules/%{kernel_version}/extra/kvmfr/kvmfr.ko

install -d %{buildroot}/usr/lib/modules-load.d
echo "kvmfr" > %{buildroot}/usr/lib/modules-load.d/kvmfr.conf

DESTDIR=%{buildroot} cmake --install client/build
desktop-file-validate %{buildroot}%{_datadir}/applications/looking-glass-client.desktop

%post
/usr/sbin/depmod -a %{kernel_version} || :

%postun
/usr/sbin/depmod -a %{kernel_version} || :

%files
/usr/lib/modules/%{kernel_version}/extra/kvmfr/kvmfr.ko

%files -n kvmfr-kmod-common
/usr/lib/modules-load.d/kvmfr.conf

%files -n looking-glass-client
%license LICENSE
%{_bindir}/looking-glass-client
%{_bindir}/.debug/
%{_datadir}/applications/looking-glass-client.desktop
%{_datadir}/icons/hicolor/scalable/apps/looking-glass.svg

%changelog
* %(date "+%a %b %d %Y") kernel-modules <reynard-linux> - %{kmod_version}-1
- Automated build by kernel-modules
- Kernel: %{kernel_version}
- LookingGlass tag: %{kmod_version}
