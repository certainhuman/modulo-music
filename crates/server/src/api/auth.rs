//! Signing in and out, first-time setup, and managing accounts.

use std::net::{IpAddr, Ipv6Addr, SocketAddr};

use axum::extract::{ConnectInfo, FromRequestParts, Path, Request, State};
use axum::http::header::{AUTHORIZATION, HeaderName};
use axum::http::request::Parts;
use axum::http::{HeaderMap, StatusCode};
use axum::middleware::Next;
use axum::response::Response;
use axum::{Extension, Json};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use super::Items;
use super::error::ApiError;
use crate::AppState;
use crate::auth::store::{self, CreateUserError};
use crate::auth::{self, CurrentSession, User, password};
use crate::library;

/// Rejects any request that does not carry the token of a live session, and
/// makes the session available to the handlers behind it.
///
/// It guards every route it is layered over, so a newly added route is
/// protected without anyone having to remember to protect it.
pub async fn require_sign_in(
    State(state): State<AppState>,
    mut request: Request,
    next: Next,
) -> Result<Response, ApiError> {
    let token = bearer_token(request.headers()).ok_or(ApiError::Unauthorized)?;
    let session = store::find_session(&state.db, &auth::hash_token(token))
        .await?
        .ok_or(ApiError::Unauthorized)?;
    request.extensions_mut().insert(session);
    Ok(next.run(request).await)
}

fn bearer_token(headers: &HeaderMap) -> Option<&str> {
    let value = headers.get(AUTHORIZATION)?.to_str().ok()?;
    let (scheme, token) = value.split_once(' ')?;
    (scheme.eq_ignore_ascii_case("Bearer") && !token.trim().is_empty()).then(|| token.trim())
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
}

#[derive(Debug, Serialize)]
pub struct SignedIn {
    /// Sent as `Authorization: Bearer <token>` with every later request.
    token: String,
    user: User,
}

#[derive(Debug, Deserialize)]
pub struct NewUser {
    username: String,
    password: String,
    #[serde(default)]
    is_admin: bool,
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

async fn start_session(
    state: &AppState,
    user: User,
    device_name: Option<&str>,
) -> Result<Json<SignedIn>, ApiError> {
    let token = auth::new_token().map_err(|error| ApiError::Internal(error.to_string()))?;
    let device_name = auth::device_name(device_name);
    store::create_session(&state.db, user.id, &token.hash, &device_name).await?;
    Ok(Json(SignedIn {
        token: token.token,
        user,
    }))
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
    Json(request): Json<Credentials>,
) -> Result<Json<SignedIn>, ApiError> {
    let username = validated(&request.username, &request.password)?;
    let password_hash = password::hash(request.password).await?;
    let user = store::create_first_user(&state.db, &username, &password_hash)
        .await?
        .ok_or(ApiError::Conflict {
            code: "already_set_up",
            message: "this server already has an account; sign in instead",
        })?;
    tracing::info!(username = %user.username, "created the first account");
    library::welcome(&state.db, user.id).await?;
    start_session(&state, user, request.device_name.as_deref()).await
}

pub async fn sign_in(
    State(state): State<AppState>,
    ClientAddress(address): ClientAddress,
    Json(request): Json<Credentials>,
) -> Result<Json<SignedIn>, ApiError> {
    let username = request.username.trim();
    let limiter = &state.sign_in_limiter;
    limiter
        .check(address, username)
        .map_err(ApiError::TooManyAttempts)?;
    let found = store::find_for_sign_in(&state.db, username).await?;
    let Some((user, stored_hash)) = found else {
        // Take as long as a real check would, and answer the same way, so
        // the reply does not give away whether the username exists.
        password::verify_nothing(request.password).await;
        limiter.failed(address, username);
        tracing::info!(%address, "sign-in with a wrong username or password");
        return Err(ApiError::InvalidCredentials);
    };
    if !password::verify(request.password, stored_hash).await {
        limiter.failed(address, username);
        tracing::info!(%address, "sign-in with a wrong username or password");
        return Err(ApiError::InvalidCredentials);
    }
    limiter.succeeded(address, username);
    start_session(&state, user, request.device_name.as_deref()).await
}

pub async fn me(Extension(session): Extension<CurrentSession>) -> Json<User> {
    Json(session.user)
}

pub async fn sign_out(
    State(state): State<AppState>,
    Extension(session): Extension<CurrentSession>,
) -> Result<StatusCode, ApiError> {
    store::delete_session(&state.db, session.id).await?;
    Ok(StatusCode::NO_CONTENT)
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
    let limiter = &state.sign_in_limiter;
    let username = &session.user.username;
    limiter
        .check(address, username)
        .map_err(ApiError::TooManyAttempts)?;
    let stored_hash = store::password_hash(&state.db, session.user.id)
        .await?
        .ok_or(ApiError::Unauthorized)?;
    if !password::verify(request.current_password, stored_hash).await {
        limiter.failed(address, username);
        return Err(ApiError::InvalidCredentials);
    }
    limiter.succeeded(address, username);
    let new_hash = password::hash(request.new_password).await?;
    store::set_password(&state.db, session.user.id, &new_hash, session.id).await?;
    Ok(StatusCode::NO_CONTENT)
}

pub async fn list_users(
    State(state): State<AppState>,
    _: Admin,
) -> Result<Json<Items<User>>, ApiError> {
    let items = store::list_users(&state.db).await?;
    Ok(Json(Items { items }))
}

pub async fn create_user(
    State(state): State<AppState>,
    _: Admin,
    Json(request): Json<NewUser>,
) -> Result<Json<User>, ApiError> {
    let username = validated(&request.username, &request.password)?;
    let password_hash = password::hash(request.password).await?;
    match store::create_user(&state.db, &username, &password_hash, request.is_admin).await {
        Ok(user) => {
            library::welcome(&state.db, user.id).await?;
            Ok(Json(user))
        }
        Err(CreateUserError::UsernameTaken) => Err(ApiError::Conflict {
            code: "username_taken",
            message: "that username is already taken",
        }),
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
    if store::delete_user(&state.db, id).await? {
        Ok(StatusCode::NO_CONTENT)
    } else {
        Err(ApiError::NotFound("user"))
    }
}
