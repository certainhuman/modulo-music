//! The server's tests from outside, through its HTTP API and its public
//! modules: one binary, so the server is linked once, with a module per
//! area. `support` holds what they share.

mod support;

mod admin;
mod api;
mod art;
mod artists;
mod auth;
mod changes;
mod collections;
mod contact;
mod devices;
mod editions;
mod fetch;
mod groups;
mod housekeeping;
mod imports;
mod library;
mod links;
mod links_from_shares;
mod listen;
mod listening;
mod local;
mod lone_songs;
mod loudness;
mod lyrics;
mod metadata_sources;
mod musicbrainz;
mod parties;
mod party_links;
mod pins;
mod plays;
mod prowlarr;
mod radio;
mod recommend;
mod share_links;
mod sharing;
mod sign_in_limits;
mod slskd;
mod sources;
mod stream;
mod upgrade;
mod web;
