package org.lwjgl.util.shaderc;

import java.nio.ByteBuffer;

import javax.annotation.Nullable;

import org.lwjgl.system.MemoryStack;
import org.lwjgl.system.NativeResource;
import org.lwjgl.system.Struct;

import static org.lwjgl.system.MemoryUtil.*;

/** Crystall stand-in for the LWJGL 3.4 struct {@code spv_diagnostic_t} (a validation message), written against LWJGL 3.3.3. */
public class SPVDiagnostic extends Struct<SPVDiagnostic> implements NativeResource {

    public static final int SIZEOF;
    public static final int ALIGNOF;
    public static final int POSITION;
    public static final int ERROR;
    public static final int ISTEXTSOURCE;

    static {
        Layout layout = __struct(
            __member(SPVPosition.SIZEOF, SPVPosition.ALIGNOF),
            __member(POINTER_SIZE),
            __member(1)
        );
        SIZEOF = layout.getSize();
        ALIGNOF = layout.getAlignment();
        POSITION = layout.offsetof(0);
        ERROR = layout.offsetof(1);
        ISTEXTSOURCE = layout.offsetof(2);

    }

    protected SPVDiagnostic(long address, @Nullable ByteBuffer container) { super(address, container); }

    public SPVDiagnostic(ByteBuffer container) { this(memAddress(container), __checkContainer(container, SIZEOF)); }

    @Override protected SPVDiagnostic create(long address, @Nullable ByteBuffer container) { return new SPVDiagnostic(address, container); }

    @Override public int sizeof() { return SIZEOF; }

    public SPVPosition position$() { return SPVPosition.create(address() + POSITION); }
    @Nullable public String errorString() { return memUTF8Safe(memGetAddress(address() + ERROR)); }
    public boolean isTextSource() { return memGetByte(address() + ISTEXTSOURCE) != 0; }
    public static SPVPosition nposition$(long struct) { return SPVPosition.create(struct + POSITION); }
    @Nullable public static String nerrorString(long struct) { return memUTF8Safe(memGetAddress(struct + ERROR)); }
    public static boolean nisTextSource(long struct) { return memGetByte(struct + ISTEXTSOURCE) != 0; }

    public static SPVDiagnostic malloc() { return new SPVDiagnostic(nmemAllocChecked(SIZEOF), null); }
    public static SPVDiagnostic calloc() { return new SPVDiagnostic(nmemCallocChecked(1, SIZEOF), null); }
    public static SPVDiagnostic create() { ByteBuffer container = BufferUtils_create(SIZEOF); return new SPVDiagnostic(memAddress(container), container); }
    public static SPVDiagnostic create(long address) { return new SPVDiagnostic(address, null); }
    @Nullable public static SPVDiagnostic createSafe(long address) { return address == NULL ? null : new SPVDiagnostic(address, null); }
    public static SPVDiagnostic malloc(MemoryStack stack) { return new SPVDiagnostic(stack.nmalloc(ALIGNOF, SIZEOF), null); }
    public static SPVDiagnostic calloc(MemoryStack stack) { return new SPVDiagnostic(stack.ncalloc(ALIGNOF, 1, SIZEOF), null); }

    private static ByteBuffer BufferUtils_create(int size) { return org.lwjgl.BufferUtils.createByteBuffer(size); }
}
