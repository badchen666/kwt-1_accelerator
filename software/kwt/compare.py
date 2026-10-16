"""Float diagnostics and exact raw-code comparisons; no silent float fallback."""
import numpy as np

def compare(reference, candidate, mode='float', atol=1e-5, rtol=1e-5, saturation_count=0, overflow_count=0):
    a, b = np.asarray(reference), np.asarray(candidate)
    if a.shape != b.shape:
        raise ValueError(f'shape mismatch: {a.shape} != {b.shape}')
    if mode == 'bits':
        if a.dtype != b.dtype:
            raise ValueError('bit comparison requires identical raw-code dtype')
        av = a.copy(order='C').view(np.uint8).reshape(a.shape+(-1,))
        bv = b.copy(order='C').view(np.uint8).reshape(b.shape+(-1,))
        bad = np.any(av != bv, axis=-1)
    elif mode == 'float':
        bad = ~(np.isfinite(a) & np.isfinite(b) & np.isclose(a, b, atol=atol, rtol=rtol, equal_nan=False))
    else:
        raise ValueError(mode)
    d = a.astype(np.float64)-b.astype(np.float64)
    finite = np.isfinite(d)
    rmse = float(np.sqrt(np.mean(d[finite]**2))) if finite.any() else None
    denom = float(np.sqrt(np.mean(a.astype(np.float64)[np.isfinite(a)]**2))) if np.isfinite(a).any() else 0
    return dict(passed=not bool(bad.any()), mode=mode, shape=list(a.shape), dtype=str(b.dtype),
        max_abs_error=float(np.max(np.abs(d[finite]))) if finite.any() else None,
        rmse=rmse, nrmse=(rmse/denom if denom and rmse is not None else (0.0 if rmse == 0 else None)),
        first_difference=list(map(int, np.argwhere(bad)[0])) if bad.any() else None,
        mismatch_count=int(bad.sum()), candidate_nonfinite=int((~np.isfinite(b)).sum()),
        saturation_count=int(saturation_count), overflow_count=int(overflow_count))

def accuracy_delta(labels, reference_logits, candidate_logits):
    y = np.asarray(labels)
    a, b = np.asarray(reference_logits), np.asarray(candidate_logits)
    if a.shape != b.shape or a.shape[0] != len(y):
        raise ValueError('same ordered manifest and classifier outputs are required')
    base = float(np.mean(a.argmax(-1) == y)*100)
    cand = float(np.mean(b.argmax(-1) == y)*100)
    return dict(reference_top1_percent=base, candidate_top1_percent=cand,
                drop_percentage_points=base-cand, graduate_accuracy_gate=base-cand <= 2.0)

def first_divergence(reference, candidate, **kwargs):
    for name, a in reference.items():
        if name not in candidate:
            return dict(name=name, error='missing checkpoint')
        result = compare(a, candidate[name], **kwargs)
        if not result['passed']:
            return dict(name=name, **result)
    return None
