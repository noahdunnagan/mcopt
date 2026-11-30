package mcopt.metal.absorb.krypton.mixin;

import io.netty.buffer.ByteBuf;
import net.minecraft.network.Varint21FrameDecoder;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Redirect;

/**
 * -Dmcopt.absorb.krypton=true: the frame splitter hands each frame over as a retained slice of the read buffer. Vanilla ends
 * decode with {@code out.add(in.readBytes(length))}, and {@code ByteBuf.readBytes(int)} allocates a buffer from the allocator and
 * copies the frame into it (netty 4.2.16, AbstractByteBuf); on a client that is one allocation plus one memcpy per inbound
 * packet, and chunk packets are tens of KB. Everything else in decode stays vanilla: the 21-bit length prefix is still read
 * through the same helper buffer, a frame that isn't fully received still rewinds and waits, a zero length still throws, and
 * the bandwidth monitor still sees the same byte counts. The returned slice shares the splitter's buffer (refcounted), which is
 * how ByteToMessageDecoder is meant to hand data on: downstream handlers consume it in the same event-loop pass and release it.
 */
@Mixin(Varint21FrameDecoder.class)
abstract class Varint21FrameDecoderMixin {
	@Redirect(method = "decode", at = @At(value = "INVOKE", target = "Lio/netty/buffer/ByteBuf;readBytes(I)Lio/netty/buffer/ByteBuf;"))
	private ByteBuf mcopt$kryptonFrame(ByteBuf in, int length) {
		return in.readRetainedSlice(length); // length >= 1 here: decode throws on a zero length frame
	}
}
