import time

import jwt

ALGORITHM = "HS256"


class AuthError(Exception):
    pass


# Cấp token có thời hạn cho phiên.
def issue(session_id: str, secret: str, ttl_s: int) -> str:
    return jwt.encode({"sid": session_id, "exp": int(time.time()) + ttl_s}, secret, ALGORITHM)


# Xác thực token và trả mã phiên.
def verify(token: str, secret: str) -> str:
    try:
        claims = jwt.decode(token, secret, algorithms=[ALGORITHM], options={"require": ["exp", "sid"]})
    except jwt.PyJWTError as e:
        raise AuthError("Token không hợp lệ hoặc đã hết hạn.") from e
    return claims["sid"]


# Lấy token từ tiêu đề Bearer hợp lệ.
def bearer(header: str | None) -> str:
    scheme, _, token = (header or "").partition(" ")
    if scheme.lower() != "bearer" or not token:
        raise AuthError("Thiếu token Bearer hợp lệ.")
    return token
