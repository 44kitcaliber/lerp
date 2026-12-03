use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, HashSet};

/// Embedded empirically verified host package map for all supported Tier-1 distros.
pub const EMBEDDED_PACKAGES_TOML: &str = include_str!("../../distros/packages.toml");

#[cfg(test)]
pub const TIER1_DISTROS: &[&str] = &["arch", "fedora", "ubuntu", "debian", "opensuse"];

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum GpuVendor {
    Intel,
    Amd,
    Nvidia,
}

impl GpuVendor {
    pub fn as_str(self) -> &'static str {
        match self {
            GpuVendor::Intel => "intel",
            GpuVendor::Amd => "amd",
            GpuVendor::Nvidia => "nvidia",
        }
    }
}

impl std::fmt::Display for GpuVendor {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(self.as_str())
    }
}

pub fn format_gpu_vendors(vendors: &[GpuVendor]) -> String {
    if vendors.is_empty() {
        return "none detected".to_string();
    }
    vendors
        .iter()
        .map(|v| v.as_str())
        .collect::<Vec<_>>()
        .join(", ")
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, clap::ValueEnum)]
#[serde(rename_all = "lowercase")]
pub enum Profile {
    Core,
    Full,
}

impl std::fmt::Display for Profile {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Profile::Core => f.write_str("core"),
            Profile::Full => f.write_str("full"),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Tier {
    Required,
    Recommended,
    Optional,
}

impl Tier {
    pub fn included_in(self, profile: Profile) -> bool {
        match profile {
            Profile::Core => self == Tier::Required,
            Profile::Full => matches!(self, Tier::Required | Tier::Recommended),
        }
    }
}

impl std::fmt::Display for Tier {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Tier::Required => f.write_str("required"),
            Tier::Recommended => f.write_str("recommended"),
            Tier::Optional => f.write_str("optional"),
        }
    }
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct DistroSpec {
    pub family: String,
    pub id_matches: Vec<String>,
    pub package_manager: String,
    pub install_cmd: Vec<String>,
    pub query_cmd: Vec<String>,
    pub portal_libexec_dir: String,
    pub pam_auth_include: String,
    #[serde(default)]
    pub selinux_enforcing_expected: bool,
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct Capability {
    pub id: String,
    pub tier: Tier,
    pub description: String,
    #[serde(default)]
    pub probe_cmds: Vec<String>,
    #[serde(default)]
    pub probe_libs: Vec<String>,
    #[serde(default)]
    pub probe_portals: Vec<String>,
    #[serde(default)]
    pub probe_python_modules: Vec<String>,
    #[serde(default)]
    pub arch: Vec<String>,
    #[serde(default)]
    pub fedora: Vec<String>,
    #[serde(default)]
    pub ubuntu: Vec<String>,
    #[serde(default)]
    pub debian: Vec<String>,
    #[serde(default)]
    pub opensuse: Vec<String>,
}

impl Capability {
    pub fn packages_for(&self, distro_key: &str) -> &[String] {
        match distro_key {
            "arch" => &self.arch,
            "fedora" => &self.fedora,
            "ubuntu" => &self.ubuntu,
            "debian" => &self.debian,
            "opensuse" => &self.opensuse,
            _ => &[],
        }
    }
}

#[derive(Debug, Clone, Default, Deserialize, Serialize)]
pub struct DistroPackageList {
    #[serde(default)]
    pub arch: Vec<String>,
    #[serde(default)]
    pub fedora: Vec<String>,
    #[serde(default)]
    pub ubuntu: Vec<String>,
    #[serde(default)]
    pub debian: Vec<String>,
    #[serde(default)]
    pub opensuse: Vec<String>,
}

impl DistroPackageList {
    pub fn packages_for(&self, distro_key: &str) -> &[String] {
        match distro_key {
            "arch" => &self.arch,
            "fedora" => &self.fedora,
            "ubuntu" => &self.ubuntu,
            "debian" => &self.debian,
            "opensuse" => &self.opensuse,
            _ => &[],
        }
    }
}

#[derive(Debug, Clone, Default, Deserialize, Serialize)]
pub struct GpuVaapiCatalog {
    #[serde(default)]
    pub intel: DistroPackageList,
    #[serde(default)]
    pub amd: DistroPackageList,
    #[serde(default)]
    pub nvidia: DistroPackageList,
}

impl GpuVaapiCatalog {
    pub fn packages_for(&self, vendor: GpuVendor, distro_key: &str) -> &[String] {
        match vendor {
            GpuVendor::Intel => self.intel.packages_for(distro_key),
            GpuVendor::Amd => self.amd.packages_for(distro_key),
            GpuVendor::Nvidia => self.nvidia.packages_for(distro_key),
        }
    }
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct PackagesCatalog {
    pub schema_version: u32,
    pub distros: BTreeMap<String, DistroSpec>,
    pub capabilities: Vec<Capability>,
    #[serde(default)]
    pub gpu_vaapi: GpuVaapiCatalog,
}

impl PackagesCatalog {
    pub fn load_embedded() -> Result<Self, String> {
        Self::from_toml_str(EMBEDDED_PACKAGES_TOML)
    }

    pub fn from_toml_str(raw: &str) -> Result<Self, String> {
        toml::from_str(raw).map_err(|e| format!("failed to parse packages.toml: {e}"))
    }

    pub fn distro(&self, key: &str) -> Option<&DistroSpec> {
        self.distros.get(key)
    }

    pub fn gpu_vaapi_packages(&self, distro_key: &str, vendors: &[GpuVendor]) -> Vec<String> {
        let mut seen = HashSet::new();
        let mut out = Vec::new();
        for &vendor in vendors {
            for pkg in self.gpu_vaapi.packages_for(vendor, distro_key) {
                if seen.insert(pkg.clone()) {
                    out.push(pkg.clone());
                }
            }
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn embedded_packages_toml_deserializes_and_is_complete() {
        let catalog = PackagesCatalog::load_embedded().expect("packages.toml must deserialize");
        assert_eq!(catalog.schema_version, 1);

        for distro in TIER1_DISTROS {
            let spec = catalog
                .distro(distro)
                .unwrap_or_else(|| panic!("missing distro entry: {distro}"));
            assert!(!spec.family.is_empty(), "{distro} family empty");
            assert!(!spec.id_matches.is_empty(), "{distro} id_matches empty");
            assert!(!spec.install_cmd.is_empty(), "{distro} install_cmd empty");
            assert!(!spec.query_cmd.is_empty(), "{distro} query_cmd empty");
            assert!(!spec.pam_auth_include.is_empty(), "{distro} pam_auth_include empty");
        }

        assert!(
            !catalog.capabilities.is_empty(),
            "capabilities must not be empty"
        );

        let mut required_count = 0;
        let mut recommended_count = 0;
        let mut optional_count = 0;

        for cap in &catalog.capabilities {
            assert!(!cap.id.is_empty());
            assert!(!cap.description.is_empty());
            let has_probe = !cap.probe_cmds.is_empty()
                || !cap.probe_libs.is_empty()
                || !cap.probe_portals.is_empty()
                || !cap.probe_python_modules.is_empty();
            assert!(has_probe, "capability {} has no probe checks", cap.id);

            for distro in TIER1_DISTROS {
                assert!(
                    !cap.packages_for(distro).is_empty(),
                    "capability {} missing packages for {}",
                    cap.id,
                    distro
                );
            }

            match cap.tier {
                Tier::Required => required_count += 1,
                Tier::Recommended => recommended_count += 1,
                Tier::Optional => optional_count += 1,
            }
        }

        assert!(required_count >= 10, "expected >= 10 required capabilities");
        assert!(recommended_count >= 2, "expected >= 2 recommended capabilities");
        assert!(optional_count >= 2, "expected >= 2 optional capabilities");
    }

    #[test]
    fn profile_tier_inclusion() {
        assert!(Tier::Required.included_in(Profile::Core));
        assert!(!Tier::Recommended.included_in(Profile::Core));
        assert!(!Tier::Optional.included_in(Profile::Core));

        assert!(Tier::Required.included_in(Profile::Full));
        assert!(Tier::Recommended.included_in(Profile::Full));
        assert!(!Tier::Optional.included_in(Profile::Full));
    }
}
