//! Signing in and out, first-time setup, and managing accounts.

use std::net::{IpAddr, Ipv6Addr, SocketAddr};

use axum::extract::{ConnectInfo, FromRequestParts, Path, Request, State};
use axum::http::header::{AUTHORIZATION, COOKIE, HeaderName, ORIGIN, REFERER, SET_COOKIE};
use axum::http::request::Parts;
use axum::http::{HeaderMap, HeaderValue, StatusCode};
use axum::middleware::Next;
use axum::response::{IntoResponse, Response};
use axum::{Extension, Json};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use super::Items;
use super::error::ApiError;
use crate::AppState;
use crate::auth::store::{self, Account, CreateUserError, Outcome, RenameError};
use crate::auth::{self, CurrentSession, User, password};
use crate::library;

/// The cookie a web browser is signed in with. The browser sends it by
/// itself with every request to the server, the audio element's included,
/// which cannot send an `Authorization` header. Its scripts cannot read it.
pub const SESSION_COOKIE: &str = "modulo_session";

/// The header the apps send with every request. A page on another site can
/// make a browser send its cookie along with a request of the page's own,
/// but it cannot add a header to it without the server's leave, which this
/// server never gives. So a request signed in by cookie that carries this
/// header comes from the web app itself.
pub const CLIENT_HEADER: HeaderName = HeaderName::from_static("x-modulo-client");

/// How long a browser keeps the cookie, in seconds: 400 days, the most
/// browsers allow. Sessions themselves do not expire, and the web app gets
/// the cookie again each time it starts.
const COOKIE_MAX_AGE: u64 = 400 * 24 * 60 * 60;

/// Set on a request signed in with the browser's cookie rather than a
/// bearer token. Holds the token, to renew the cookie with.
#[derive(Clone)]
pub struct SignedInByCookie(String);

/// Rejects any request that does not carry the token of a live session, and
/// makes the session available to the handlers behind it.
///
/// The token comes as `Authorization: Bearer`, or failing that, from a web
/// browser, in the session cookie.
///
/// It guards every route it is layered over, so a newly added route is
/// protected without anyone having to remember to protect it.
pub async fn require_sign_in(
    State(state): State<AppState>,
    mut request: Request,
    next: Next,
) -> Result<Response, ApiError> {
    let headers = request.headers();
    let (token, by_cookie) = match bearer_token(headers) {
        Some(token) => (token.to_owned(), false),
        None => {
            let token = cookie_token(headers).ok_or(ApiError::Unauthorized)?;
            // Reading is harmless, whoever asks; anything else must come
            // from the web app itself.
            if !request.method().is_safe() && !headers.contains_key(CLIENT_HEADER) {
                return Err(ApiError::ClientHeaderRequired);
            }
            (token.to_owned(), true)
        }
    };
    let session = store::find_session(&state.db, &auth::hash_token(&token))
        .await?
        .ok_or(ApiError::Unauthorized)?;
    if by_cookie {
        request.extensions_mut().insert(SignedInByCookie(token));
    }
    request.extensions_mut().insert(session);
    Ok(next.run(request).await)
}

fn bearer_token(headers: &HeaderMap) -> Option<&str> {
    let value = headers.get(AUTHORIZATION)?.to_str().ok()?;
    let (scheme, token) = value.split_once(' ')?;
    (scheme.eq_ignore_ascii_case("Bearer") && !token.trim().is_empty()).then(|| token.trim())
}

/// The token in the browser's session cookie, if it sent one.
fn cookie_token(headers: &HeaderMap) -> Option<&str> {
    headers
        .get_all(COOKIE)
        .iter()
        .filter_map(|value| value.to_str().ok())
        .flat_map(|cookies| cookies.split(';'))
        .find_map(|cookie| {
            let (name, value) = cookie.trim().split_once('=')?;
            (name == SESSION_COOKIE && !value.is_empty()).then_some(value)
        })
}

/// The `Set-Cookie` value that signs a browser in with `token`, or with
/// `None`, signs it out.
fn session_cookie(token: Option<&str>, headers: &HeaderMap) -> Result<HeaderValue, ApiError> {
    let (value, max_age) = match token {
        Some(token) => (token, COOKIE_MAX_AGE),
        None => ("", 0),
    };
    let secure = if from_https_page(headers) {
        "; Secure"
    } else {
        ""
    };
    let cookie = format!(
        "{SESSION_COOKIE}={value}; Path=/; Max-Age={max_age}; HttpOnly; SameSite=Strict{secure}"
    );
    HeaderValue::try_from(cookie).map_err(|error| ApiError::Internal(error.to_string()))
}

/// Whether the request comes from a page served over HTTPS, as the browser
/// says in `Origin`, which it sends with every POST, or failing that in
/// `Referer`. The server speaks plain HTTP, often behind a proxy that adds
/// HTTPS, so the browser is the one to ask. A cookie set from such a page
/// is only ever sent back over HTTPS.
fn from_https_page(headers: &HeaderMap) -> bool {
    headers
        .get(ORIGIN)
        .or_else(|| headers.get(REFERER))
        .and_then(|value| value.to_str().ok())
        .is_some_and(|page| page.starts_with("https://"))
}

/// Extracts the current session, refusing anyone who is not an administrator.
pub struct Admin(pub CurrentSession);

impl<S: Send + Sync> FromRequestParts<S> for Admin {
    type Rejection = ApiError;

    async fn from_request_parts(parts: &mut Parts, _state: &S) -> Result<Self, Self::Rejection> {
        let session = parts
            .extensions
            .get::<CurrentSession>()
            .ok_or(ApiError::Unauthorized)?;
        if !session.user.is_admin {
            return Err(ApiError::Forbidden);
        }
        Ok(Self(session.clone()))
    }
}

/// Who a request comes from, as far as can be told: the address that
/// connected, or behind a trusted reverse proxy, the address it passed on.
pub struct ClientAddress(pub IpAddr);

const X_FORWARDED_FOR: HeaderName = HeaderName::from_static("x-forwarded-for");

impl FromRequestParts<AppState> for ClientAddress {
    type Rejection = std::convert::Infallible;

    async fn from_request_parts(
        parts: &mut Parts,
        state: &AppState,
    ) -> Result<Self, Self::Rejection> {
        // Requests handed to the router directly, as in tests, have no
        // connection; they all count as one unknown address.
        let peer = parts
            .extensions
            .get::<ConnectInfo<SocketAddr>>()
            .map_or(IpAddr::V6(Ipv6Addr::UNSPECIFIED), |info| info.0.ip());
        let forwarded = parts
            .headers
            .get_all(X_FORWARDED_FOR)
            .iter()
            .filter_map(|value| value.to_str().ok());
        Ok(Self(state.trusted_proxies.client_address(peer, forwarded)))
    }
}

#[derive(Debug, Serialize)]
pub struct SetupStatus {
    /// True until the first account has been created.
    needs_setup: bool,
}

#[derive(Debug, Deserialize)]
pub struct Credentials {
    username: String,
    password: String,
    /// Shown to the person when they review where they are signed in.
    device_name: Option<String>,
    /// Whether to sign in a web browser, with the session cookie, rather
    /// than with a token in the answer.
    #[serde(default)]
    cookie: bool,
}

#[derive(Debug, Serialize)]
pub struct SignedIn {
    /// Sent as `Authorization: Bearer <token>` with every later request.
    /// Left out when the browser was given the cookie instead.
    #[serde(skip_serializing_if = "Option::is_none")]
    token: Option<String>,
    user: User,
}

#[derive(Debug, Deserialize)]
pub struct NewUser {
    username: String,
    password: String,
    #[serde(default)]
    is_admin: bool,
}

/// What to change of an account; what is left out stays as it is.
#[derive(Debug, Deserialize)]
pub struct AccountChange {
    is_admin: Option<bool>,
    disabled: Option<bool>,
}

#[derive(Debug, Deserialize)]
pub struct NewUsername {
    username: String,
}

#[derive(Debug, Deserialize)]
pub struct PasswordReset {
    new_password: String,
}

#[derive(Debug, Deserialize)]
pub struct PasswordChange {
    current_password: String,
    new_password: String,
}

fn validated(username: &str, password: &str) -> Result<String, ApiError> {
    auth::validate_password(password).map_err(ApiError::BadRequest)?;
    auth::validate_username(username)
        .map(str::to_owned)
        .map_err(ApiError::BadRequest)
}

/// Refuses to sign a browser in by cookie unless the web app itself asks,
/// so that another site's page cannot sign a visitor in to an account of
/// its choosing.
fn check_cookie_request(cookie: bool, headers: &HeaderMap) -> Result<(), ApiError> {
    if cookie && !headers.contains_key(CLIENT_HEADER) {
        return Err(ApiError::ClientHeaderRequired);
    }
    Ok(())
}

/// Starts a session for `user`, whose password, with the hash `checked`,
/// was found to be right. Its token goes in the answer, or with `cookie`,
/// into the browser's session cookie and nowhere else.
async fn start_session(
    state: &AppState,
    user: User,
    checked: &str,
    device_name: Option<&str>,
    cookie: bool,
    headers: &HeaderMap,
) -> Result<Response, ApiError> {
    let token = auth::new_token().map_err(|error| ApiError::Internal(error.to_string()))?;
    let device_name = auth::device_name(device_name);
    if !store::start_session(&state.db, user.id, checked, &token.hash, &device_name).await? {
        return Err(ApiError::InvalidCredentials);
    }
    if !cookie {
        let token = Some(token.token);
        return Ok(Json(SignedIn { token, user }).into_response());
    }
    let cookie = session_cookie(Some(&token.token), headers)?;
    let signed_in = SignedIn { token: None, user };
    Ok(([(SET_COOKIE, cookie)], Json(signed_in)).into_response())
}

pub async fn setup_status(State(state): State<AppState>) -> Result<Json<SetupStatus>, ApiError> {
    Ok(Json(SetupStatus {
        needs_setup: !store::has_users(&state.db).await?,
    }))
}

/// Creates the first account, an administrator, and signs it in. Only works
/// while the server has no accounts at all.
pub async fn set_up(
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(request): Json<Credentials>,
) -> Result<Response, ApiError> {
    check_cookie_request(request.cookie, &headers)?;
    let username = validated(&request.username, &request.password)?;
    let already_set_up = ApiError::Conflict {
        code: "already_set_up",
        message: "this server already has an account; sign in instead",
    };
    // Before the password is hashed, which anyone could otherwise have the
    // server do over and over.
    if store::has_users(&state.db).await? {
        return Err(already_set_up);
    }
    let password_hash = password::hash(request.password).await?;
    let user = store::create_first_user(&state.db, &username, &password_hash)
        .await?
        .ok_or(already_set_up)?;
    tracing::info!(username = %user.username, "created the first account");
    library::welcome(&state.db, user.id).await?;
    let device_name = request.device_name.as_deref();
    start_session(
        &state,
        user,
        &password_hash,
        device_name,
        request.cookie,
        &headers,
    )
    .await
}

pub async fn sign_in(
    State(state): State<AppState>,
    ClientAddress(address): ClientAddress,
    headers: HeaderMap,
    Json(request): Json<Credentials>,
) -> Result<Response, ApiError> {
    check_cookie_request(request.cookie, &headers)?;
    let username = request.username.trim();
    let attempt = state
        .sign_in_limiter
        .attempt(address, username)
        .map_err(ApiError::TooManyAttempts)?;
    let found = store::find_for_sign_in(&state.db, username).await?;
    let right = match &found {
        Some(found) => password::verify(request.password, found.password_hash.clone()).await,
        // Take as long as a real check would, and answer the same way, so
        // the reply does not give away whether the username exists.
        None => password::verify_nothing(request.password)
            .await
            .map(|()| false),
    };
    let found = match (right, found) {
        (Ok(true), Some(found)) => {
            attempt.succeeded();
            found
        }
        (Err(error), _) => {
            attempt.unchecked();
            return Err(error.into());
        }
        _ => {
            tracing::info!(%address, "sign-in with a wrong username or password");
            return Err(ApiError::InvalidCredentials);
        }
    };
    let checked = found.password_hash;
    // Only once the password is found right, so that it gives away nothing
    // to someone guessing.
    if found.disabled {
        return Err(ApiError::AccountDisabled);
    }
    let device_name = request.device_name.as_deref();
    start_session(
        &state,
        found.user,
        &checked,
        device_name,
        request.cookie,
        &headers,
    )
    .await
}

/// The account signed in. A browser signed in by cookie is given the cookie
/// again, good for another 400 days: the web app asks this each time it
/// starts.
pub async fn me(
    Extension(session): Extension<CurrentSession>,
    cookie: Option<Extension<SignedInByCookie>>,
    headers: HeaderMap,
) -> Result<Response, ApiError> {
    let mut response = Json(session.user).into_response();
    if let Some(Extension(SignedInByCookie(token))) = cookie {
        let cookie = session_cookie(Some(&token), &headers)?;
        response.headers_mut().insert(SET_COOKIE, cookie);
    }
    Ok(response)
}

/// Ends the session the request is signed in with. A browser signed in by
/// cookie is told to forget it.
pub async fn sign_out(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
    cookie: Option<Extension<SignedInByCookie>>,
    headers: HeaderMap,
) -> Result<Response, ApiError> {
    store::delete_session(&state.db, session.id).await?;
    state.devices.signed_out(session.user.id, session.id);
    let mut response = StatusCode::NO_CONTENT.into_response();
    if cookie.is_some() {
        let forget = session_cookie(None, &headers)?;
        response.headers_mut().insert(SET_COOKIE, forget);
    }
    Ok(response)
}

/// Changes the caller's own password and signs them out on every other
/// device.
pub async fn change_password(
    State(state): State<AppState>,
    ClientAddress(address): ClientAddress,
    Extension(session): Extension<CurrentSession>,
    Json(request): Json<PasswordChange>,
) -> Result<StatusCode, ApiError> {
    auth::validate_password(&request.new_password).map_err(ApiError::BadRequest)?;
    // A stolen token must not be a way to guess the password behind it.
    let attempt = state
        .sign_in_limiter
        .attempt(address, &session.user.username)
        .map_err(ApiError::TooManyAttempts)?;
    let stored_hash = store::password_hash(&state.db, session.user.id)
        .await?
        .ok_or(ApiError::Unauthorized)?;
    match password::verify(request.current_password, stored_hash.clone()).await {
        Ok(true) => attempt.succeeded(),
        Ok(false) => return Err(ApiError::InvalidCredentials),
        Err(error) => {
            attempt.unchecked();
            return Err(error.into());
        }
    }
    let new_hash = password::hash(request.new_password).await?;
    let changed = store::set_password(
        &state.db,
        session.user.id,
        &stored_hash,
        &new_hash,
        session.id,
    )
    .await?;
    if !changed {
        // Reset or disabled meanwhile, which signed this device out as well.
        return Err(ApiError::Unauthorized);
    }
    state
        .devices
        .signed_out_everywhere(session.user.id, Some(session.id));
    Ok(StatusCode::NO_CONTENT)
}

pub async fn list_users(
    State(state): State<AppState>,
    _: Admin,
) -> Result<Json<Items<Account>>, ApiError> {
    let items = store::list_accounts(&state.db).await?;
    Ok(Json(Items { items }))
}

pub async fn create_user(
    State(state): State<AppState>,
    Admin(session): Admin,
    Json(request): Json<NewUser>,
) -> Result<Json<User>, ApiError> {
    let username = validated(&request.username, &request.password)?;
    let password_hash = password::hash(request.password).await?;
    let created = store::create_user_as(
        &state.db,
        session.user.id,
        &username,
        &password_hash,
        request.is_admin,
    )
    .await;
    match created {
        Ok(user) => {
            library::welcome(&state.db, user.id).await?;
            Ok(Json(user))
        }
        Err(CreateUserError::UsernameTaken) => Err(ApiError::Conflict {
            code: "username_taken",
            message: "that username is already taken",
        }),
        Err(CreateUserError::Refused(outcome)) => Err(refusal(outcome)),
        Err(CreateUserError::Database(error)) => Err(error.into()),
    }
}

/// Deletes an account and signs it out everywhere.
pub async fn delete_user(
    State(state): State<AppState>,
    Admin(session): Admin,
    Path(id): Path<Uuid>,
) -> Result<StatusCode, ApiError> {
    // Whoever is asking stays, so the server always keeps an administrator.
    if id == session.user.id {
        return Err(ApiError::Conflict {
            code: "cannot_delete_self",
            message: "you cannot delete the account you are signed in with",
        });
    }
    // What others saw of it goes with it.
    let owned = super::changed::owned_by(&state, id).await;
    done(store::delete_user(&state.db, session.user.id, id).await?)?;
    state.devices.signed_out_everywhere(id, None);
    super::changed::tell_others(&state, id, owned);
    Ok(StatusCode::NO_CONTENT)
}

/// Makes an account an administrator or no longer one, and disables or
/// enables it.
pub async fn change_user(
    State(state): State<AppState>,
    Admin(session): Admin,
    Path(id): Path<Uuid>,
    Json(change): Json<AccountChange>,
) -> Result<Json<Account>, ApiError> {
    let AccountChange { is_admin, disabled } = change;
    if is_admin.is_none() && disabled.is_none() {
        return Err(ApiError::BadRequest(
            "give is_admin, disabled or both".to_owned(),
        ));
    }
    // As with deleting: whoever is asking stays an administrator.
    if id == session.user.id {
        return Err(ApiError::Conflict {
            code: "cannot_change_self",
            message: "you cannot change the role of, or disable, the account you are signed in with",
        });
    }
    done(store::change_account(&state.db, session.user.id, id, is_admin, disabled).await?)?;
    if disabled == Some(true) {
        state.devices.signed_out_everywhere(id, None);
    }
    store::find_account(&state.db, id)
        .await?
        .map(Json)
        .ok_or(ApiError::NotFound("user"))
}

/// Gives an account another username, one's own among them. It stays
/// signed in everywhere, and keeps its library, playlists and links.
pub async fn rename_user(
    State(state): State<AppState>,
    Admin(session): Admin,
    Path(id): Path<Uuid>,
    Json(request): Json<NewUsername>,
) -> Result<Json<Account>, ApiError> {
    let username = auth::validate_username(&request.username).map_err(ApiError::BadRequest)?;
    match store::rename_account(&state.db, session.user.id, id, username).await {
        Ok(outcome) => done(outcome)?,
        Err(RenameError::UsernameTaken) => {
            return Err(ApiError::Conflict {
                code: "username_taken",
                message: "that username is already taken",
            });
        }
        Err(RenameError::Database(error)) => return Err(error.into()),
    }
    // Others see its name on what it shares.
    let owned = super::changed::owned_by(&state, id).await;
    super::changed::tell_others(&state, id, owned);
    store::find_account(&state.db, id)
        .await?
        .map(Json)
        .ok_or(ApiError::NotFound("user"))
}

/// Gives another account a new password and signs it out everywhere.
pub async fn reset_password(
    State(state): State<AppState>,
    Admin(session): Admin,
    Path(id): Path<Uuid>,
    Json(request): Json<PasswordReset>,
) -> Result<StatusCode, ApiError> {
    // One's own takes the current password, so that a stolen token is not
    // enough to change it.
    if id == session.user.id {
        return Err(ApiError::Conflict {
            code: "cannot_reset_self",
            message: "change your own password in Settings, with your current one",
        });
    }
    auth::validate_password(&request.new_password).map_err(ApiError::BadRequest)?;
    let hash = password::hash(request.new_password).await?;
    done(store::reset_password(&state.db, session.user.id, id, &hash).await?)?;
    state.devices.signed_out_everywhere(id, None);
    Ok(StatusCode::NO_CONTENT)
}

/// Turns what became of a change to an account into the answer to give.
fn done(outcome: Outcome) -> Result<(), ApiError> {
    match outcome {
        Outcome::Done => Ok(()),
        refused => Err(refusal(refused)),
    }
}

/// What to answer someone whose change as an administrator changed nothing.
pub(super) fn refusal(outcome: Outcome) -> ApiError {
    match outcome {
        Outcome::CallerGone => ApiError::Unauthorized,
        Outcome::CallerNotAdmin => ApiError::Forbidden,
        Outcome::NoSuchAccount => ApiError::NotFound("user"),
        Outcome::Done => ApiError::Internal("a change both made and refused".to_owned()),
    }
}
