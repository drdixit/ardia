use crate::{Pixels, Point, Window};

impl Window {
    #[allow(missing_docs)]
    pub fn with_hitbox_shift<R>(
        &mut self,
        shift: Point<Pixels>,
        f: impl FnOnce(&mut Self) -> R,
    ) -> R {
        let outer = self.hitbox_shift;
        self.hitbox_shift = outer + shift;
        let result = f(self);
        self.hitbox_shift = outer;
        result
    }
}
