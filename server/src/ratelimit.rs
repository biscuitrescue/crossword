//! Per-client-IP token bucket for the endpoints that check a password or
//! send email. Each request costs one token; tokens refill evenly over a
//! minute, up to `AUTH_RATE_LIMIT_PER_MINUTE`.

use std::{
    collections::HashMap,
    net::{IpAddr, SocketAddr},
    sync::Mutex,
    time::{Duration, Instant},
};

use axum::{
    extract::{ConnectInfo, Request, State},
    http::HeaderMap,
    middleware::Next,
    response::{IntoResponse, Response},
};

use crate::{error::AppError, AppState};

/// Above this many tracked clients, idle ones are dropped on the next check.
const MAX_TRACKED: usize = 50_000;

pub struct RateLimiter {
    capacity: f64,
    per_second: f64,
    buckets: Mutex<HashMap<IpAddr, Bucket>>,
}

struct Bucket {
    tokens: f64,
    updated: Instant,
}

impl RateLimiter {
    pub fn new(per_minute: u32) -> Self {
        let capacity = f64::from(per_minute.max(1));
        RateLimiter { capacity, per_second: capacity / 60.0, buckets: Mutex::new(HashMap::new()) }
    }

    /// Takes one token for `ip`. On refusal, returns how long until one is free.
    pub fn check(&self, ip: IpAddr) -> Result<(), Duration> {
        self.check_at(ip, Instant::now())
    }

    fn check_at(&self, ip: IpAddr, now: Instant) -> Result<(), Duration> {
        let mut buckets = self.buckets.lock().unwrap();
        if buckets.len() >= MAX_TRACKED {
            self.prune_locked(&mut buckets, now);
        }
        let bucket = buckets.entry(ip).or_insert(Bucket { tokens: self.capacity, updated: now });
        let elapsed = now.saturating_duration_since(bucket.updated).as_secs_f64();
        bucket.tokens = (bucket.tokens + elapsed * self.per_second).min(self.capacity);
        bucket.updated = now;
        if bucket.tokens >= 1.0 {
            bucket.tokens -= 1.0;
            Ok(())
        } else {
            Err(Duration::from_secs_f64((1.0 - bucket.tokens) / self.per_second))
        }
    }

    /// Forgets clients whose bucket has refilled completely.
    pub fn prune(&self) {
        let mut buckets = self.buckets.lock().unwrap();
        self.prune_locked(&mut buckets, Instant::now());
    }

    fn prune_locked(&self, buckets: &mut HashMap<IpAddr, Bucket>, now: Instant) {
        let full_after = self.capacity / self.per_second;
        buckets.retain(|_, b| now.saturating_duration_since(b.updated).as_secs_f64() < full_after);
    }
}

/// The client's IP: the last `X-Forwarded-For` hop when the server runs
/// behind a trusted proxy, otherwise the TCP peer.
pub fn client_ip(headers: &HeaderMap, peer: Option<SocketAddr>, trust_proxy: bool) -> Option<IpAddr> {
    if trust_proxy {
        // The proxy appends the address it saw, so the last entry is the one
        // the client can't forge.
        let forwarded = headers
            .get_all("x-forwarded-for")
            .iter()
            .filter_map(|v| v.to_str().ok())
            .flat_map(|v| v.split(','))
            .filter_map(|ip| ip.trim().parse().ok())
            .next_back();
        if forwarded.is_some() {
            return forwarded;
        }
    }
    peer.map(|p| p.ip())
}

pub async fn limit(State(state): State<AppState>, req: Request, next: Next) -> Response {
    let peer = req.extensions().get::<ConnectInfo<SocketAddr>>().map(|c| c.0);
    // Without connection info (in-process tests) every caller shares one bucket.
    let ip = client_ip(req.headers(), peer, state.config.trust_proxy_headers)
        .unwrap_or(IpAddr::from([0, 0, 0, 0]));
    match state.rate_limiter.check(ip) {
        Ok(()) => next.run(req).await,
        Err(wait) => AppError::TooManyRequests(wait.as_secs().max(1)).into_response(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn refuses_after_capacity_and_refills() {
        let limiter = RateLimiter::new(2);
        let ip = IpAddr::from([10, 0, 0, 1]);
        let t0 = Instant::now();
        assert!(limiter.check_at(ip, t0).is_ok());
        assert!(limiter.check_at(ip, t0).is_ok());
        let wait = limiter.check_at(ip, t0).unwrap_err();
        assert!(wait.as_secs() >= 29 && wait.as_secs() <= 30, "{wait:?}");
        // Another client has its own bucket.
        assert!(limiter.check_at(IpAddr::from([10, 0, 0, 2]), t0).is_ok());
        // One token is back after 30 s.
        assert!(limiter.check_at(ip, t0 + Duration::from_secs(31)).is_ok());
    }

    #[test]
    fn forwarded_for_is_used_only_when_trusted() {
        let mut headers = HeaderMap::new();
        headers.insert("x-forwarded-for", "1.2.3.4, 5.6.7.8".parse().unwrap());
        let peer = Some(SocketAddr::from(([127, 0, 0, 1], 9000)));
        assert_eq!(client_ip(&headers, peer, true), Some(IpAddr::from([5, 6, 7, 8])));
        assert_eq!(client_ip(&headers, peer, false), Some(IpAddr::from([127, 0, 0, 1])));
        assert_eq!(client_ip(&HeaderMap::new(), peer, true), Some(IpAddr::from([127, 0, 0, 1])));
    }
}
