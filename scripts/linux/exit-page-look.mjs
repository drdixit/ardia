const WAIT = [11, 80, 189];
export const waitButton = ({ width, height, pixels }) => {
  let [left, right, top, bottom, count] = [width, 0, height, 0, 0];
  for (let y = 150; y < 700; y += 1) for (let x = 200; x < 1270; x += 1) {
    const at = (y * width + x) * 3;
    if (Math.abs(pixels[at] - WAIT[0]) + Math.abs(pixels[at + 1] - WAIT[1]) + Math.abs(pixels[at + 2] - WAIT[2]) > 12) continue;
    [left, right, top, bottom, count] = [Math.min(left, x), Math.max(right, x), Math.min(top, y), Math.max(bottom, y), count + 1];
  }
  const box = { width: right - left, height: bottom - top };
  return count > 1500 && box.width > 70 && box.width < 130 && box.height > 25 && box.height < 60 ? { x: left - 55, y: Math.round((top + bottom) / 2) } : null;
};

export const showsCrashed = ({ width, pixels }) => {
  const white = (x, y) => [0, 1, 2].every((channel) => pixels[(y * width + x) * 3 + channel] > 250);
  let ink = 0;
  let blue = 0;
  for (let y = 340; y < 560; y += 1) for (let x = 420; x < 1050; x += 1) {
    const at = (y * width + x) * 3;
    if (pixels[at] < 110 && pixels[at + 1] < 110 && pixels[at + 2] < 110) ink += 1;
    if (Math.abs(pixels[at] - WAIT[0]) + Math.abs(pixels[at + 1] - WAIT[1]) + Math.abs(pixels[at + 2] - WAIT[2]) <= 12) blue += 1;
  }
  return white(230, 190) && white(300, 700) && white(1200, 250) && ink > 300 && blue > 1500;
};
