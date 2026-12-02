package mcopt.metal.absorb.entityculling.mixin;

import mcopt.metal.absorb.entityculling.EntityCulling;
import net.minecraft.client.renderer.culling.Frustum;
import net.minecraft.client.renderer.entity.EntityRenderer;
import net.minecraft.world.entity.Entity;
import net.minecraft.world.phys.AABB;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.Shadow;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfoReturnable;

/**
 * -Dmcopt.absorb.entityculling: an entity that vanilla already found in the frustum is dropped when the box it draws can only be
 * behind solid blocks. Hooking the return keeps vanilla's answer (super.shouldRender, the leash test) in charge of everything else:
 * this only ever turns a true into a false.
 */
@Mixin(EntityRenderer.class)
abstract class EntityRendererCullMixin<T extends Entity> {
	@Shadow
	protected abstract AABB getBoundingBoxForCulling(T entity, float partialTicks);

	@Shadow
	protected abstract boolean affectedByCulling(T entity);

	@Inject(method = "shouldRender", at = @At("RETURN"), cancellable = true)
	private void mcopt$cull(T entity, Frustum frustum, double camX, double camY, double camZ, float partialTicks, CallbackInfoReturnable<Boolean> cir) {
		if (!cir.getReturnValueZ()) return;
		AABB box = this.getBoundingBoxForCulling(entity, partialTicks);
		if (EntityCulling.cullEntity(entity, box, camX, camY, camZ, this.affectedByCulling(entity))) cir.setReturnValue(false);
	}
}
