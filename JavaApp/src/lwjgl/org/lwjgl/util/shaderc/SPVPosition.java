package org.lwjgl.util.shaderc;

import java.nio.ByteBuffer;

import javax.annotation.Nullable;

import org.lwjgl.system.MemoryStack;
import org.lwjgl.system.NativeResource;
import org.lwjgl.system.Struct;

import static org.lwjgl.system.MemoryUtil.*;

/** Crystall stand-in for the LWJGL 3.4 struct {@code spv_position_t} (where a diagnostic points), written against LWJGL 3.3.3. */
public class SPVPosition extends Struct<SPVPosition> implements NativeResource {

    public static final int SIZEOF;
    public static final int ALIGNOF;
    public static final int LINE;
    public static final int COLUMN;
    public static final int INDEX;

    static {
        Layout layout = __struct(
            __member(POINTER_SIZE),
            __member(POINTER_SIZE),
            __member(POINTER_SIZE)
        );
        SIZEOF = layout.getSize();
        ALIGNOF = layout.getAlignment();
        LINE = layout.offsetof(0);
        COLUMN = layout.offsetof(1);
        INDEX = layout.offsetof(2);

    }

    protected SPVPosition(long address, @Nullable ByteBuffer container) { super(address, container); }

    public SPVPosition(ByteBuffer container) { this(memAddress(container), __checkContainer(container, SIZEOF)); }

    @Override protected SPVPosition create(long address, @Nullable ByteBuffer container) { return new SPVPosition(address, container); }

    @Override public int sizeof() { return SIZEOF; }

    public long line() { return memGetAddress(address() + LINE); }
    public long column() { return memGetAddress(address() + COLUMN); }
    public long index() { return memGetAddress(address() + INDEX); }
    public SPVPosition line(long value) { memPutAddress(address() + LINE, value); return this; }
    public SPVPosition column(long value) { memPutAddress(address() + COLUMN, value); return this; }
    public SPVPosition index(long value) { memPutAddress(address() + INDEX, value); return this; }
    public SPVPosition set(long line, long column, long index) { line(line); column(column); index(index); return this; }
    public SPVPosition set(SPVPosition src) { memCopy(src.address(), address(), SIZEOF); return this; }
    public static long nline(long struct) { return memGetAddress(struct + LINE); }
    public static long ncolumn(long struct) { return memGetAddress(struct + COLUMN); }
    public static long nindex(long struct) { return memGetAddress(struct + INDEX); }
    public static void nline(long struct, long value) { memPutAddress(struct + LINE, value); }
    public static void ncolumn(long struct, long value) { memPutAddress(struct + COLUMN, value); }
    public static void nindex(long struct, long value) { memPutAddress(struct + INDEX, value); }

    public static SPVPosition malloc() { return new SPVPosition(nmemAllocChecked(SIZEOF), null); }
    public static SPVPosition calloc() { return new SPVPosition(nmemCallocChecked(1, SIZEOF), null); }
    public static SPVPosition create() { ByteBuffer container = BufferUtils_create(SIZEOF); return new SPVPosition(memAddress(container), container); }
    public static SPVPosition create(long address) { return new SPVPosition(address, null); }
    @Nullable public static SPVPosition createSafe(long address) { return address == NULL ? null : new SPVPosition(address, null); }
    public static SPVPosition malloc(MemoryStack stack) { return new SPVPosition(stack.nmalloc(ALIGNOF, SIZEOF), null); }
    public static SPVPosition calloc(MemoryStack stack) { return new SPVPosition(stack.ncalloc(ALIGNOF, 1, SIZEOF), null); }

    private static ByteBuffer BufferUtils_create(int size) { return org.lwjgl.BufferUtils.createByteBuffer(size); }
}
