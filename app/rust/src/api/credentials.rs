//! The operating system's credential store, where the app keeps the token
//! that proves it is signed in.
//!
//! That is the Credential Manager on Windows, the Keychain on macOS and the
//! Secret Service on Linux. Android has no equivalent here; the app uses its
//! private storage there instead.

use flutter_rust_bridge::frb;

/// The name the stored secrets are filed under in the system's store.
#[cfg(any(windows, target_os = "macos", target_os = "linux"))]
const SERVICE: &str = "Modulo";

/// Whether this platform has a credential store this module can use.
#[frb(sync)]
pub fn credential_store_available() -> bool {
    cfg!(any(windows, target_os = "macos", target_os = "linux"))
}

/// The secret saved for `account`, or `None` if there is none.
pub fn credential_read(account: String) -> anyhow::Result<Option<String>> {
    #[cfg(any(windows, target_os = "macos", target_os = "linux"))]
    {
        use keyring::v1::{Entry, Error};
        match Entry::new(SERVICE, &account)?.get_password() {
            Ok(secret) => Ok(Some(secret)),
            Err(Error::NoEntry) => Ok(None),
            Err(error) => Err(error.into()),
        }
    }
    #[cfg(not(any(windows, target_os = "macos", target_os = "linux")))]
    {
        drop(account);
        Ok(None)
    }
}

/// Saves `secret` for `account`, replacing any earlier one.
pub fn credential_write(account: String, secret: String) -> anyhow::Result<()> {
    #[cfg(any(windows, target_os = "macos", target_os = "linux"))]
    {
        keyring::v1::Entry::new(SERVICE, &account)?.set_password(&secret)?;
        Ok(())
    }
    #[cfg(not(any(windows, target_os = "macos", target_os = "linux")))]
    {
        drop((account, secret));
        anyhow::bail!("this platform has no credential store")
    }
}

/// Forgets the secret saved for `account`. Forgetting one that was never
/// saved is not an error.
pub fn credential_delete(account: String) -> anyhow::Result<()> {
    #[cfg(any(windows, target_os = "macos", target_os = "linux"))]
    {
        use keyring::v1::{Entry, Error};
        match Entry::new(SERVICE, &account)?.delete_credential() {
            Ok(()) | Err(Error::NoEntry) => Ok(()),
            Err(error) => Err(error.into()),
        }
    }
    #[cfg(not(any(windows, target_os = "macos", target_os = "linux")))]
    {
        drop(account);
        Ok(())
    }
}
