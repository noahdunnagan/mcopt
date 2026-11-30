package mcopt.metal.absorb.krypton.mixin;

import io.netty.buffer.ByteBuf;
import io.netty.buffer.Unpooled;
import net.minecraft.network.CompressionDecoder;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Redirect;

/**
 * -Dmcopt.absorb.krypton=true: with compression on (every connection after login), a frame under the threshold is sent
 * uncompressed and the decompressor hands it on with {@code in.readBytes(in.readableBytes())}, a second allocation and copy of
 * the same bytes the splitter just decoded. That is the branch most packets take (the small ones), so it is the same fix as
 * Varint21FrameDecoderMixin applied to the copy that is left. A compressed frame is untouched: it is inflated into its own
 * buffer, as vanilla does.
 */
@Mixin(CompressionDecoder.class)
abstract class CompressionDecoderMixin {
	@Redirect(method = "decode", at = @At(value = "INVOKE", target = "Lio/netty/buffer/ByteBuf;readBytes(I)Lio/netty/buffer/ByteBuf;"))
	private ByteBuf mcopt$kryptonUncompressed(ByteBuf in, int length) {
		if (length == 0) return Unpooled.EMPTY_BUFFER; // vanilla's readBytes(0) answer, kept as is
		return in.readRetainedSlice(length);
	}
}
