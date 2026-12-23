"""Python runs this at start-up inside `spark-torch` (it is on PYTHONPATH there). Two fixes for the GB10, where the GPU
uses the machine's own memory:

1. Model loading. transformers copies weights to the GPU straight from the memory-mapped safetensors file. On the GB10
   the GPU reads those pages through the CPU's page tables, which goes at 0.1-0.2 GB/s and leaves a private copy of
   every page in host memory: a 57 GB model needs twice that and gets killed while loading. Copying each tensor to
   ordinary memory first avoids both. The file also stays in the page cache, and the driver fails (NV_ERR_NO_MEMORY,
   which can end in a freeze) when that leaves no free pages, although the kernel could reclaim them; so the file's
   pages are let go when free memory gets low. Seen with transformers 5.24.1 and 5.27.1; SPARK_TORCH_STOCK_LOADER=1
   turns it off.

2. Running out of memory. The driver does not refuse an allocation that does not fit: the machine freezes, or other
   programs get killed (NVIDIA bug 7154590). So PyTorch is limited to what is available when the process first uses the
   GPU, less RESERVE_GIB, and raises torch.OutOfMemoryError beyond that. A job that sets its own limit keeps it:
   torch.cuda.set_per_process_memory_fraction(), or PYTORCH_ALLOC_CONF=per_process_memory_fraction:1.0 for none.
   vLLM does not look at that limit and plans for 92% of all memory, so it is told to plan for the limit.
"""
import os
import sys

# earlyoom acts at 3.7 GiB available. CUDA itself takes 0.6 GiB plus 1.4% of what is allocated: 2 GiB for a full machine.
RESERVE_GIB = 7
VLLM_GIB = 1
# The driver started failing with 1-4 GiB free.
FREE_GIB = 12


class _Hook:
    """Patches a module right after its import, so that nothing is imported or changed before."""

    @staticmethod
    def find_spec(name, path=None, target=None):
        patch = _patches.pop(name, None)
        if patch is None:
            return None
        import importlib.util

        spec = importlib.util.find_spec(name)
        if spec is not None and hasattr(spec.loader, "exec_module"):
            stock = spec.loader.exec_module

            def exec_module(module):
                stock(module)
                patch(module)

            spec.loader.exec_module = exec_module
        return spec


def _meminfo(key):
    with open("/proc/meminfo") as f:
        return next(int(line.split()[1]) for line in f if line.startswith(key + ":")) * 1024


def _limit_memory(cuda):
    def warn(why):
        print(f"spark-torch: no memory limit set, so running out of memory can take the machine down ({why}; "
              "usercustomize.py in the dotfiles)", file=sys.stderr)

    def limit():
        conf = os.environ.get("PYTORCH_ALLOC_CONF", "") + os.environ.get("PYTORCH_CUDA_ALLOC_CONF", "")
        if "per_process_memory_fraction" in conf:
            return
        try:
            total = cuda.get_device_properties(0).total_memory
            fraction = (_meminfo("MemAvailable") - RESERVE_GIB * 2**30) / total
            cuda.set_per_process_memory_fraction(min(1.0, max(0.01, fraction)), 0)
        except (AttributeError, OSError, RuntimeError, StopIteration, ValueError) as e:
            warn(repr(e))

    if hasattr(cuda, "_lazy_call"):
        cuda._lazy_call(limit)  # runs when CUDA starts, not now
    else:
        warn("PyTorch no longer has torch.cuda._lazy_call")


def _limit_vllm(utils):
    def warn(why):
        print(f"spark-torch: vLLM does not know the memory limit, so set --gpu-memory-utilization to 0.85 or less ({why}; "
              "usercustomize.py in the dotfiles)", file=sys.stderr)

    stock = getattr(utils, "request_memory", None)
    if stock is None:
        warn("it no longer has request_memory")
        return

    def request_memory(*args, **kwargs):
        import torch

        try:
            snapshot, config = args[:2]
            limit = torch.cuda.get_per_process_memory_fraction()
            if limit < 1:  # vLLM overshoots its plan by 1.3-1.6 GiB
                limit = round(max(0.01, limit - VLLM_GIB * 2**30 / snapshot.total_memory), 3)
            if limit < config.gpu_memory_utilization:
                print(f"spark-torch: vLLM may use {limit} of the memory, not {config.gpu_memory_utilization}: "
                      "the rest is in use or reserved", file=sys.stderr)
                config.gpu_memory_utilization = limit
        except (AttributeError, RuntimeError, TypeError, ValueError) as e:
            warn(repr(e))
        return stock(*args, **kwargs)

    utils.request_memory = request_memory


def _mapped_file(address):
    """(start, size, path) of the file mapping that holds `address`."""
    with open("/proc/self/maps") as f:
        for line in f:
            field = line.rstrip("\n").split(None, 5)
            start, end = (int(x, 16) for x in field[0].split("-"))
            if start <= address < end:
                return (start, end - start, field[5]) if field[-1].startswith("/") else None
    return None


def _drop_file(start, size, path):
    """Unmaps the file's pages and drops them from the page cache; a later access reads them from the file again."""
    import contextlib
    import ctypes
    import mmap

    with open("/proc/self/smaps") as f:
        for line in f:
            if line.startswith(f"{start:x}-{start + size:x} "):
                break
        changed = next((line.split()[1] for line in f if line.startswith("Anonymous:")), "?")
    if changed != "0":  # pages written to since would be lost
        return
    ctypes.CDLL(None).madvise(ctypes.c_void_p(start), ctypes.c_size_t(size), mmap.MADV_DONTNEED)
    with contextlib.suppress(OSError), open(path, "rb") as f:
        os.posix_fadvise(f.fileno(), 0, 0, os.POSIX_FADV_DONTNEED)


def _fast_loader(module):
    import ctypes
    import inspect
    import threading

    import torch

    stock = getattr(module, "_materialize_copy", None)
    if stock is None or list(inspect.signature(stock).parameters) != ["tensor", "device", "dtype"]:
        print("spark-torch: transformers changed its weight loader, so the fast GB10 path is off "
              "(usercustomize.py in the dotfiles)", file=sys.stderr)
        return

    files, copied, lock = {}, 0, threading.Lock()

    def release_oldest_file(address):
        with lock:
            files[_mapped_file(address)] = None  # a dict keeps the order
            if _meminfo("MemFree") > FREE_GIB * 2**30:
                return
            oldest = next(iter(files))
            del files[oldest]
        if oldest:
            _drop_file(*oldest)

    def copy(tensor):
        # clone() uses 20 threads for each of the four loader threads, and they slow each other down: 25 s, not 18.
        if not tensor.is_contiguous():
            return tensor.clone()
        new = torch.empty_like(tensor)
        ctypes.memmove(new.data_ptr(), tensor.data_ptr(), tensor.nbytes)
        return new

    def _materialize_copy(tensor, device=None, dtype=None):
        nonlocal copied
        if device is not None and torch.device(device).type == "cuda":
            tensor = tensor[...]
            if tensor.device.type == "cpu":
                address, tensor = tensor.data_ptr(), copy(tensor)
                copied += tensor.nbytes
                if copied > 2**28:
                    copied = 0
                    release_oldest_file(address)
        return stock(tensor, device, dtype)

    module._materialize_copy = _materialize_copy


_patches = {"torch.cuda": _limit_memory, "vllm.v1.worker.utils": _limit_vllm}
if not os.environ.get("SPARK_TORCH_STOCK_LOADER"):
    _patches["transformers.core_model_loading"] = _fast_loader
sys.meta_path.insert(0, _Hook)
