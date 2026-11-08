"""Finite FP32 RNE addition, integer oracle and vector GRS3 implementation."""
import numpy as np

CONFIG_ID='FADD-F32-RNE-GRS3-v0'


def rne(value,shift):
    if shift<=0:return value<<(-shift)
    quotient,remainder=divmod(value,1<<shift);half=1<<(shift-1)
    return quotient+(remainder>half or (remainder==half and quotient&1))


def scalar(a,b):
    a=int(a);b=int(b)
    if not 0<=a<=0xffffffff or not 0<=b<=0xffffffff:raise ValueError('expected FP32 encodings')
    parts=[]
    for raw in (a,b):
        exponent=(raw>>23)&255
        if exponent==255:return 0,1
        mantissa=(raw&0x7fffff)|((1<<23) if exponent else 0)
        parts.append(((-mantissa if raw>>31 else mantissa),exponent-150 if exponent else -149))
    power=min(p[1] for p in parts)
    total=sum(m<<(e-power) for m,e in parts)
    if total==0:return 0,0
    magnitude=abs(total);msb=magnitude.bit_length()-1;exponent=msb+power
    sign=int(total<0)<<31
    if exponent < -126:
        significand=magnitude<<(power+149)
        return sign|significand,0
    significand=rne(magnitude,msb-23)
    if significand==1<<24:significand>>=1;exponent+=1
    if exponent>=128:return 0,2
    return sign|((exponent+127)<<23)|(significand&0x7fffff),0


def bits(a,b):
    a=np.asarray(a);b=np.asarray(b)
    if a.dtype!=np.uint32 or b.dtype!=np.uint32:raise ValueError('expected uint32 FP32 encodings')
    a,b=np.broadcast_arrays(a,b)
    magnitude_a=a&np.uint32(0x7fffffff);magnitude_b=b&np.uint32(0x7fffffff)
    swap=magnitude_a<magnitude_b
    large=np.where(swap,b,a);small=np.where(swap,a,b)
    exponent_a=((large>>23)&255).astype(np.int64);exponent_b=((small>>23)&255).astype(np.int64)
    invalid=(exponent_a==255)|(exponent_b==255)
    mantissa_a=(large&0x7fffff).astype(np.int64)|np.where(exponent_a!=0,1<<23,0)
    mantissa_b=(small&0x7fffff).astype(np.int64)|np.where(exponent_b!=0,1<<23,0)
    exponent_a=np.maximum(exponent_a,1);exponent_b=np.maximum(exponent_b,1)
    shift=np.minimum(exponent_a-exponent_b,27)
    x=mantissa_a<<3;y=mantissa_b<<3
    aligned=(y>>shift)|((y&((np.int64(1)<<shift)-1))!=0)
    total=np.where((large>>31)==(small>>31),x+aligned,x-aligned)
    carry=total>=(1<<27)
    total=np.where(carry,(total>>1)|((total&1)!=0),total);exponent=exponent_a+carry
    test=total.copy();msb=np.zeros_like(total)
    for step in (16,8,4,2,1):
        move=test>=(1<<step);test=np.where(move,test>>step,test);msb+=np.where(move,step,0)
    left=np.minimum(np.maximum(26-msb,0),exponent-1)
    total=total<<left;exponent-=left
    significand=total>>3;remainder=total&7
    significand+=((remainder>4)|((remainder==4)&((significand&1)!=0)))
    carry=significand==(1<<24)
    significand=np.where(carry,significand>>1,significand);exponent+=carry
    overflow=exponent>=255
    exponent=np.where((exponent==1)&(significand<(1<<23)),0,exponent)
    encoded=(((large>>31).astype(np.int64)<<31)|(exponent<<23)|(significand&0x7fffff)).astype(np.uint32)
    encoded=np.where(significand==0,np.uint32(0),encoded)
    error=np.where(invalid,1,np.where(overflow,2,0)).astype(np.uint8)
    return np.where(error!=0,np.uint32(0),encoded).astype(np.uint32),error


def add(a,b):
    a=np.asarray(a,dtype=np.float32);b=np.asarray(b,dtype=np.float32)
    result,error=bits(a.view(np.uint32),b.view(np.uint32))
    if np.any(error==1):raise ValueError('nonfinite FP32 add operand')
    if np.any(error==2):raise OverflowError('FP32 add result overflow')
    return result.view(np.float32).astype(np.float64)
