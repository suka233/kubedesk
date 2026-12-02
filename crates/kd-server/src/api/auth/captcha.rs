use std::sync::Arc;

use axum::{Extension, Json, extract::State as AxumState};
use base64::{Engine, prelude::BASE64_STANDARD};
use serde_json::{Value, json};
use sqlx::SqliteConnection;
use subtle::ConstantTimeEq;

use crate::{
    State,
    api::{Result, hash, now, random, stamp},
    client_address::ClientAddress,
};

const VALID_FOR: i64 = 120_000;
const LENGTH: usize = 5;
const WIDTH: usize = 164;
const HEIGHT: usize = 48;

// Each glyph is a five-column, seven-row bitmap.
const GLYPHS: [(char, [u8; 7]); 32] = [
    ('2', [14, 17, 1, 2, 4, 8, 31]),
    ('3', [30, 1, 1, 14, 1, 1, 30]),
    ('4', [2, 6, 10, 18, 31, 2, 2]),
    ('5', [31, 16, 16, 30, 1, 1, 30]),
    ('6', [6, 8, 16, 30, 17, 17, 14]),
    ('7', [31, 1, 2, 4, 4, 8, 8]),
    ('8', [14, 17, 17, 14, 17, 17, 14]),
    ('9', [14, 17, 17, 15, 1, 2, 12]),
    ('A', [14, 17, 17, 31, 17, 17, 17]),
    ('B', [30, 17, 17, 30, 17, 17, 30]),
    ('C', [14, 17, 16, 16, 16, 17, 14]),
    ('D', [30, 17, 17, 17, 17, 17, 30]),
    ('E', [31, 16, 16, 30, 16, 16, 31]),
    ('F', [31, 16, 16, 30, 16, 16, 16]),
    ('G', [14, 17, 16, 23, 17, 17, 14]),
    ('H', [17, 17, 17, 31, 17, 17, 17]),
    ('J', [7, 2, 2, 2, 2, 18, 12]),
    ('K', [17, 18, 20, 24, 20, 18, 17]),
    ('L', [16, 16, 16, 16, 16, 16, 31]),
    ('M', [17, 27, 21, 21, 17, 17, 17]),
    ('N', [17, 25, 21, 19, 17, 17, 17]),
    ('P', [30, 17, 17, 30, 16, 16, 16]),
    ('Q', [14, 17, 17, 17, 21, 18, 13]),
    ('R', [30, 17, 17, 30, 20, 18, 17]),
    ('S', [15, 16, 16, 14, 1, 1, 30]),
    ('T', [31, 4, 4, 4, 4, 4, 4]),
    ('U', [17, 17, 17, 17, 17, 17, 14]),
    ('V', [17, 17, 17, 17, 17, 10, 4]),
    ('W', [17, 17, 17, 21, 21, 27, 17]),
    ('X', [17, 17, 10, 4, 10, 17, 17]),
    ('Y', [17, 17, 10, 4, 4, 4, 4]),
    ('Z', [31, 1, 2, 4, 8, 16, 31]),
];

pub(crate) async fn get_captcha(
    AxumState(state): AxumState<Arc<State>>,
    Extension(client): Extension<ClientAddress>,
) -> Result<Json<Value>> {
    state.auth.limit(&client.rate_key("captcha"), 60).await?;
    let (answer, image) = generate()?;
    let id = random(24)?;
    let expires = now() + VALID_FOR;
    sqlx::query(
        "INSERT INTO login_captchas (id_hash, ip, answer_hash, expires_at) VALUES (?, ?, ?, ?)",
    )
    .bind(hash(&id))
    .bind(client.ip.map(|ip| ip.to_string()).unwrap_or_default())
    .bind(answer_hash(&id, &answer))
    .bind(expires)
    .execute(&state.store.pool)
    .await?;
    Ok(Json(json!({
        "captcha_id":id,
        "image_base64":BASE64_STANDARD.encode(image),
        "content_type":"image/png",
        "expires_at":stamp(expires),
    })))
}

pub(super) async fn consume(
    conn: &mut SqliteConnection,
    ip: &str,
    id: &str,
    answer: &str,
    at: i64,
) -> Result<bool> {
    if id.len() != 32 {
        return Ok(false);
    }
    let expected: Option<String> = sqlx::query_scalar(
        "DELETE FROM login_captchas WHERE id_hash = ? AND ip = ? AND expires_at > ?
         RETURNING answer_hash",
    )
    .bind(hash(id))
    .bind(ip)
    .bind(at)
    .fetch_optional(conn)
    .await?;
    Ok(expected.is_some_and(|expected| {
        answer.len() == LENGTH
            && bool::from(
                expected
                    .as_bytes()
                    .ct_eq(answer_hash(id, answer).as_bytes()),
            )
    }))
}

fn answer_hash(id: &str, answer: &str) -> String {
    hash(&format!("{id}:{}", answer.to_ascii_uppercase()))
}

fn generate() -> anyhow::Result<(String, Vec<u8>)> {
    let mut entropy = [0; 315];
    getrandom::getrandom(&mut entropy).map_err(|_| anyhow::anyhow!("random source unavailable"))?;
    let mut pixels = vec![244; WIDTH * HEIGHT];
    for dot in entropy[15..].chunks_exact(3) {
        let x = usize::from(dot[0]) % WIDTH;
        let y = usize::from(dot[1]) % HEIGHT;
        pixels[y * WIDTH + x] = 128 + (dot[2] % 90);
    }
    let mut answer = String::with_capacity(LENGTH);
    for (index, seed) in entropy[..15].chunks_exact(3).enumerate() {
        let (character, glyph) = GLYPHS[usize::from(seed[0]) % GLYPHS.len()];
        answer.push(character);
        let x = 9 + index * 29 + usize::from(seed[1] % 6);
        let y = 6 + usize::from(seed[2] % 10);
        for (row, pattern) in glyph.into_iter().enumerate() {
            let slant = if seed[1] % 2 == 0 { row } else { 6 - row };
            for column in 0..5 {
                if pattern & (1 << (4 - column)) != 0 {
                    for dy in 0..4 {
                        let start = (y + row * 4 + dy) * WIDTH + x + slant + column * 4;
                        pixels[start..start + 4].fill(28 + seed[2] % 42);
                    }
                }
            }
        }
    }

    let mut image = Vec::new();
    let mut encoder = png::Encoder::new(&mut image, WIDTH as u32, HEIGHT as u32);
    encoder.set_color(png::ColorType::Grayscale);
    encoder.write_header()?.write_image_data(&pixels)?;
    Ok((answer, image))
}
