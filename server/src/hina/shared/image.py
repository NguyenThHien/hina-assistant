# Chuẩn hóa ảnh trước khi nhận dạng chữ, vật thể và phân tích cảnh.

import io
from dataclasses import dataclass

from PIL import Image, ImageOps

from hina.shared.geometry import Box


@dataclass(frozen=True)
class ImageFrame:
    image: bytes
    captured_at: float


# Không cắt được vùng ảnh (ảnh hỏng hoặc box suy biến).
class CropError(ValueError):
    pass


# Cắt vùng chuẩn hóa trong biên ảnh và trả ảnh JPEG.
def crop(image: bytes, box: Box, *, min_side_px: int = 8) -> bytes:
    try:
        im = Image.open(io.BytesIO(image))
        im.load()
    except Exception as e:
        raise CropError("Ảnh không hợp lệ.") from e
    im = im.convert("RGB")
    w, h = im.size
    x1 = max(0, min(w, round(box[0] * w)))
    y1 = max(0, min(h, round(box[1] * h)))
    x2 = max(0, min(w, round(box[2] * w)))
    y2 = max(0, min(h, round(box[3] * h)))
    if x2 - x1 < min_side_px or y2 - y1 < min_side_px:
        raise CropError("Vùng cắt ảnh quá nhỏ hoặc không hợp lệ.")
    out = io.BytesIO()
    im.crop((x1, y1, x2, y2)).save(out, format="JPEG", quality=90)
    return out.getvalue()


# Kiểm tra ảnh, sửa hướng máy ảnh và giới hạn kích thước.
def prepare_image(image: bytes, max_side: int = 1280, max_pixels: int = 16_000_000) -> bytes:
    try:
        with Image.open(io.BytesIO(image)) as source:
            if source.width * source.height > max_pixels:
                raise ValueError("Ảnh vượt giới hạn số điểm ảnh.")
            source.load()
            # Giữ nguyên JPEG đã chuẩn hóa để tránh giảm chất lượng do mã hóa lặp lại.
            if (
                source.format == "JPEG"
                and source.mode == "RGB"
                and max(source.size) <= max_side
                and source.getexif().get(274, 1) == 1
            ):
                return image
            normalized = ImageOps.exif_transpose(source).convert("RGB")
            normalized.thumbnail((max_side, max_side))
            output = io.BytesIO()
            normalized.save(output, "JPEG", quality=85)
            return output.getvalue()
    except (OSError, ValueError, Image.DecompressionBombError) as error:
        raise CropError("Ảnh không hợp lệ.") from error
