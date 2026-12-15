//! The operating system's credential store, where the app keeps the token
//! that proves it is signed in.
//!
//! That is the Credential Manager on Windows, the Keychain on macOS and iOS
//! and the Secret Service on Linux. Android has no equivalent here; the app
//! uses its private storage there instead.

use flutter_rust_bridge::frb;

#[cfg(any(windows, target_os = "macos", target_os = "linux"))]
use keyring::v1::{Entry, Error};
#[cfg(target_os = "ios")]
use keyring_core::{Entry, Error};

/// The name the stored secrets are filed under in the system's store.
#[cfg(any(windows, target_os = "macos", target_os = "linux", target_os = "ios"))]
const SERVICE: &str = "Modulo";

/// The store's entry for `account`.
#[cfg(any(windows, target_os = "macos", target_os = "linux"))]
fn entry(account: &str) -> Result<Entry, Error> {
    Entry::new(SERVICE, account)
}

/// The Keychain's entry for `account`. keyring's own `Entry` refuses iOS, so
/// this builds one in the store it would wrap. The token can be read from
/// the first unlock after the phone starts, not only while it is unlocked,
/// since iOS may start the app in the background with the screen locked to
/// finish its downloads; and it stays on this phone, out of backups, as on
/// Android.
#[cfg(target_os = "ios")]
fn entry(account: &str) -> Result<Entry, Error> {
    use apple_native_keyring_store::protected::{AccessPolicy, Cred};
    Cred::build(
        SERVICE,
        account,
        AccessPolicy::AfterFirstUnlockThisDeviceOnly,
        None,
        false,
    )
}

/// Whether this platform has a credential store this module can use.
#[frb(sync)]
pub fn credential_store_available() -> bool {
    cfg!(any(
        windows,
        target_os = "macos",
        target_os = "linux",
        target_os = "ios"
    ))
}

/// The secret saved for `account`, or `None` if there is none.
pub fn credential_read(account: String) -> anyhow::Result<Option<String>> {
    #[cfg(any(windows, target_os = "macos", target_os = "linux", target_os = "ios"))]
    {
        match entry(&account)?.get_password() {
            Ok(secret) => Ok(Some(secret)),
            Err(Error::NoEntry) => Ok(None),
            Err(error) => Err(error.into()),
        }
    }
    #[cfg(not(any(windows, target_os = "macos", target_os = "linux", target_os = "ios")))]
    {
        drop(account);
        Ok(None)
    }
}

/// Saves `secret` for `account`, replacing any earlier one.
pub fn credential_write(account: String, secret: String) -> anyhow::Result<()> {
    #[cfg(any(windows, target_os = "macos", target_os = "linux", target_os = "ios"))]
    {
        entry(&account)?.set_password(&secret)?;
        Ok(())
    }
    #[cfg(not(any(windows, target_os = "macos", target_os = "linux", target_os = "ios")))]
    {
        drop((account, secret));
        anyhow::bail!("this platform has no credential store")
    }
}

/// Forgets the secret saved for `account`. Forgetting one that was never
/// saved is not an error.
pub fn credential_delete(account: String) -> anyhow::Result<()> {
    #[cfg(any(windows, target_os = "macos", target_os = "linux", target_os = "ios"))]
    {
        match entry(&account)?.delete_credential() {
            Ok(()) | Err(Error::NoEntry) => Ok(()),
            Err(error) => Err(error.into()),
        }
    }
    #[cfg(not(any(windows, target_os = "macos", target_os = "linux", target_os = "ios")))]
    {
        drop(account);
        Ok(())
    }
}
