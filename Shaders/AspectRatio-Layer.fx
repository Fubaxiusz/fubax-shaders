/*------------------.
| :: Description :: |
'-------------------/

Aspect Ratio PS (version 1.4.0) - custom, speed-optimized filtering

Copyright:
2019-2026 © Jakub Maksymilian Fober, claude, chatgpt, aya

License:
This work is licensed under the Creative Commons
Attribution 4.0 Unported License.
To view a copy of this license, visit
http://creativecommons.org/licenses/by/4.0/

Modifications (filtering):
 - Kernel weights are computed once per axis (separable), not per tap
 - Catmull-Rom / B-Spline / Mitchell / Gaussian / Lanczos2 use the GPU's
	bilinear hardware to merge neighbouring texels:
	ASPECT_RATIO_CUBIC_TAPS: 5 / 9 taps
	Before: 16 / 36 (for Lanczos2)
 - Pixels outside the picture (borders) skip filtering completely
 - New: Sharp Bilinear (1 tap)

Modifications (Layer):
 - Layer functions merged in from Layer.fx (version 0.2) by CeeJay.dk,
   seri14 & Marot Satil (MIT License): image layer with position, scale and blend.
 - Layer can be drawn above the image, or below it (visible only in the borders).
 - The layer is only sampled where it is visible.
 - Set ASPECT_RATIO_USE_LAYER to 0 to remove the layer (and the need for the image file).
 - The separate background texture (ASPECT_RATIO_USE_TEXTURE) was removed: the layer
   does the same job ("Below image" + "Stretch to screen"), so only one image is needed.
   The alpha of the background color was only used by that texture and is gone too.
 - Preprocessor names LAYER_SOURCE / LAYER_SIZE_X / LAYER_SIZE_Y / LAYER_SINGLECHANNEL
   are the same as in Layer.fx, so existing definitions keep working.

Modifications (Fisheye):
 - Horizontal fisheye lens ported from Fisheye Horizontal.fx
   (credits: icelaglace, Pascal aka Marty McFly, Insomnia, Marot Satil).
   Options: Fisheye Distortion, Fisheye Distortion Cubic, Colorshift.
 - The lens is applied to the picture (after proportions and scaling), so the picture
   borders follow the curve. The Layer is not distorted, it stays flat on the screen.
 - Colorshift = 0 costs nothing. Otherwise the picture is read 3 times (once per color channel).
 - Set ASPECT_RATIO_USE_FISHEYE to 0 to remove the lens (and its options) completely.
*/

/*-------------.
| :: Macros :: |
'-------------*/

// Automatically add quotation marks to filenames
#define FILE_NAME(x) #x
#define FILE_NAME_EXPAND(x) FILE_NAME(x)

// Catmull-Rom / Mitchell / Lanczos2 tap count: 5 (fast) or 9 (exact)
#ifndef ASPECT_RATIO_CUBIC_TAPS
    #define ASPECT_RATIO_CUBIC_TAPS 5
#endif

// Layer (1 = enabled, 0 = removed completely)
#ifndef ASPECT_RATIO_USE_LAYER
    #define ASPECT_RATIO_USE_LAYER 0
#endif

#if ASPECT_RATIO_USE_LAYER
    #ifndef LAYER_SOURCE
        #define LAYER_SOURCE Layer.png
    #endif
    #ifndef LAYER_SIZE_X
        #define LAYER_SIZE_X 1280
    #endif
    #ifndef LAYER_SIZE_Y
        #define LAYER_SIZE_Y 720
    #endif
    #if LAYER_SINGLECHANNEL
        #define LAYER_TEXFORMAT R8
    #else
        #define LAYER_TEXFORMAT RGBA8
    #endif
#endif

// Fisheye lens (1 = enabled, 0 = removed completely)
#ifndef ASPECT_RATIO_USE_FISHEYE
    #define ASPECT_RATIO_USE_FISHEYE 0
#endif

/*--------------.
| :: Commons :: |
'--------------*/

#include "ReShadeUI.fxh"
#include "ReShade.fxh"

/*-----------.
| :: Menu :: |
'-----------*/

uniform float A
<	__UNIFORM_SLIDER_FLOAT1
ui_label = "Correct proportions";
ui_category = "Aspect ratio";
ui_min = -1f; ui_max = 1f;
ui_step = 0.005;
> = 0.0;

uniform bool FIX_VRC <
	ui_type = "boolean";
	ui_label = "Vertical Resolution Correction";
	ui_tooltip = "Example CPS2: (384×224 > 4:3)";
	ui_category = "Aspect ratio";
> = false;

uniform float Zoom
< __UNIFORM_SLIDER_FLOAT1
    ui_units    = "%";
    ui_label    = "Scale image (%)";
    ui_category = "Aspect ratio";
ui_min  = 0;
ui_max  = 200.0;
ui_step = 1.0;
> = 0;

uniform float ReduceImage
< __UNIFORM_SLIDER_FLOAT1
    ui_units    = "%";
    ui_label    = "Reduce image (%)";
    ui_category = "Aspect ratio";
ui_min  = 0;
ui_max  = 200.0;
ui_step = 1.0;
> = 0;

uniform float ia_XPOS <
	ui_type = "drag";
	ui_min = -1.0;
	ui_max = 1.0;
	ui_step = 0.005;
	ui_label = "X Modifier";
	ui_tooltip = "Image Adjustment";
> = 0.0;

uniform float ia_YPOS <
	ui_type = "drag";
	ui_min = -1.0;
	ui_max = 1.0;
	ui_step = 0.005;
	ui_label = "Y Modifier";
	ui_tooltip = "Image Adjustment";
> = 0.0;

#if ASPECT_RATIO_USE_FISHEYE
uniform float fFisheyeDistortion <
	ui_type = "slider";
	ui_min = -0.300; ui_max = 0.700;
	ui_step = 0.005;
	ui_label = "Fisheye Distortion";
	ui_tooltip = "Distortion of image. 0.0 = off.";
	ui_category = "Fisheye";
> = 0.0;

uniform float fFisheyeDistortionCubic <
	ui_type = "slider";
	ui_min = -0.300; ui_max = 0.700;
	ui_step = 0.005;
	ui_label = "Fisheye Distortion Cubic";
	ui_tooltip = "Distortion of image, cube based (acts stronger towards the edges). 0.0 = off.";
	ui_category = "Fisheye";
> = 0.0;

uniform bool UseLensValid <
    ui_type = "boolean";
    ui_label = "Fisheye Validity Check";
    ui_tooltip = "Reject areas where the fisheye mapping folds back.";
    ui_category = "Fisheye";
> = false;

uniform float fFisheyeColorshift <
	ui_type = "slider";
	ui_min = -0.10; ui_max = 0.10;
	ui_step = 0.0005;
	ui_label = "Colorshift";
	ui_tooltip = "Amount of color shifting (chromatic aberration). 0.0 = off.\nWhen not 0.0 the picture is read 3 times per pixel, so it is slower with the bicubic filters.";
	ui_category = "Fisheye";
> = 0.0;
#endif

uniform int FilterMode <
	ui_type = "combo";
	ui_label = "Scaling filter";
	ui_category = "Filtering";
	ui_tooltip =
		"Texture reads per pixel:\n"
		"Nearest, Linear, Sharp Bilinear: 1\n"
		"B-Spline, Gaussian: 4\n"
		"Catmull-Rom, Mitchell, Lanczos2: 5 (9 with ASPECT_RATIO_CUBIC_TAPS 9)";
	ui_items =
		"Nearest (Point)\0"
		"Linear\0"
		"Sharp Bilinear\0"
		"Bicubic (Catmull-Rom)\0"
		"Bicubic (B-Spline)\0"
		"Mitchell-Netravali\0"
		"Gaussian\0"
		"Lanczos2\0";
> = 1;

uniform float SharpBilinear
<	__UNIFORM_SLIDER_FLOAT1
	ui_label = "Sharp Bilinear sharpness";
	ui_tooltip = "1.0 = same as Linear. Higher = crisper pixels with only narrow blended edges.";
	ui_category = "Filtering";
	ui_min = 1.0; ui_max = 12.0;
	ui_step = 0.1;
> = 4.0;

uniform bool UsePictureMask <
    ui_type = "boolean";
    ui_label = "Background Mask";
    ui_tooltip = "Enable smooth masking at the picture borders.";
    ui_category = "Borders";
> = false;

uniform float3 Color
<	__UNIFORM_COLOR_FLOAT3
	ui_label = "Background color";
	ui_tooltip = "Color of the borders. For a picture in the borders use the Layer (order: Below image).";
	ui_category = "Borders";
> = float3(0.027, 0.027, 0.027);

#if ASPECT_RATIO_USE_LAYER
uniform int Layer_Blend
<	__UNIFORM_SLIDER_INT1
    ui_label = "Layer Blend";
    ui_tooltip = "Layer Alpha (0 = layer off).";
    ui_category = "Layer";
    ui_step = 1;
    ui_min = 0;
    ui_max = 255;
> = 255;

uniform int Layer_Order
<	ui_type = "combo";
	ui_label = "Layer order";
	ui_tooltip = "Above image: drawn over everything (overlay, bezel, logo).\nBelow image: drawn only behind the picture, i.e. visible in the borders (wallpaper / background image).";
	ui_category = "Layer";
	ui_items =
		"Above image\0"
		"Below image (borders)\0";
> = 0;

uniform int Layer_Fit
<	ui_type = "combo";
	ui_label = "Layer type size";
	ui_tooltip = "Native pixels: the image keeps its own pixel size (as in Layer.fx).\nStretch to screen: the image covers the whole screen at Scale 1.0 (use this for a background picture).";
	ui_category = "Layer";
	ui_items =
		"Native pixels\0"
		"Stretch to screen\0";
> = 0;

uniform float2 Layer_Pos
<	__UNIFORM_DRAG_FLOAT2
	ui_label = "Layer Position (x/y)";
	ui_category = "Layer";
	ui_min = 0.0; ui_max = 1.0;
	ui_step = (1.0 / 200.0);
> = float2(0.5, 0.5);

uniform float Layer_Scale
< __UNIFORM_DRAG_FLOAT1
    ui_units = "%";
    ui_label = "Layer Scale (%)";
    ui_category = "Layer";
    ui_min = 1.0;
    ui_max = 200.0;
    ui_step = 1.0;
> = 100.0;

uniform float Layer_Aspect
<
    __UNIFORM_SLIDER_FLOAT1
    ui_label = "Layer Aspect Ratio";
    ui_category = "Layer";
    ui_min = -1.0;
    ui_max = 1.0;
    ui_step = 0.005;
> = 0.0;
#endif

/*---------------.
| :: Textures :: |
'---------------*/

#if ASPECT_RATIO_USE_LAYER
texture Layer_Tex
< source = FILE_NAME_EXPAND(LAYER_SOURCE); >
{
	Format = LAYER_TEXFORMAT;
	Width  = LAYER_SIZE_X;
	Height = LAYER_SIZE_Y;
};

sampler Layer_Sampler
{
	Texture  = Layer_Tex;
	AddressU = BORDER;
	AddressV = BORDER;
};
#endif

/*----------------.
| :: Filtering :: |
'----------------*/

sampler BackBufferNearest
{
	Texture = ReShade::BackBufferTex;
	MinFilter = POINT;
	MagFilter = POINT;
	MipFilter = POINT;
	AddressU = CLAMP;
	AddressV = CLAMP;
};

sampler BackBufferLinear
{
	Texture = ReShade::BackBufferTex;
	MinFilter = LINEAR;
	MagFilter = LINEAR;
	MipFilter = LINEAR;
	AddressU = CLAMP;
	AddressV = CLAMP;
};

#define FILTER_PI 3.14159265358979323846

static const float2 SRC_SIZE = float2(BUFFER_WIDTH, BUFFER_HEIGHT);
static const float2 SRC_RCP  = float2(BUFFER_RCP_WIDTH, BUFFER_RCP_HEIGHT);

// Bilinear read at q, given in "texel centers are integers" coordinates:
// q = (i, j) returns texel (i, j) exactly, q = (i + 0.5, j) is a 50/50 mix of i and i+1.
float3 Tap(float2 q)
{
	return tex2Dlod(BackBufferLinear, float4((q + 0.5) * SRC_RCP, 0.0, 0.0)).rgb;
}

// --- 1D kernel weights ---------------------------------------------------
// For a fractional position t (0..1), returns the weights of the 4 texels
// at distances (1+t, t, 1-t, 2-t).

// Mitchell-Netravali family: Catmull-Rom (B=0, C=0.5), B-Spline (B=1, C=0),
// Mitchell (B=C=1/3). Weights sum to 1.
float BCInner(float x, float B, float C) // 0 <= x < 1
{
	return ((12.0 - 9.0*B - 6.0*C) * x*x*x
	      + (-18.0 + 12.0*B + 6.0*C) * x*x
	      + (6.0 - 2.0*B)) / 6.0;
}

float BCOuter(float x, float B, float C) // 1 <= x < 2
{
	return ((-B - 6.0*C) * x*x*x
	      + (6.0*B + 30.0*C) * x*x
	      + (-12.0*B - 48.0*C) * x
	      + (8.0*B + 24.0*C)) / 6.0;
}

float4 BCWeights(float t, float B, float C)
{
	return float4(BCOuter(1.0 + t, B, C), BCInner(t, B, C),
	              BCInner(1.0 - t, B, C), BCOuter(2.0 - t, B, C));
}

float GaussianW(float x)
{
	// sigma = 0.5  ->  exp(-x^2 / (2 * 0.25))
	return exp(-2.0 * x * x);
}

float4 GaussianWeights(float t)
{
	float4 w = float4(GaussianW(1.0 + t), GaussianW(t), GaussianW(1.0 - t), GaussianW(2.0 - t));
	return w / dot(w, 1.0);
}

float Lanczos2W(float x)
{
	x = abs(x);
	if (x < 0.00001)
		return 1.0;
	float px = FILTER_PI * x;
	return sin(px) * sin(px * 0.5) / (px * px * 0.5);
}

float4 LanczosWeights(float t)
{
	float4 w = float4(Lanczos2W(1.0 + t), Lanczos2W(t), Lanczos2W(1.0 - t), Lanczos2W(2.0 - t));
	return w / dot(w, 1.0);
}

float4 KernelWeights(float t)
{
	// Menu order: 3 Catmull-Rom, 4 B-Spline, 5 Mitchell, 6 Gaussian, 7 Lanczos2
	if (FilterMode == 3) return BCWeights(t, 0.0, 0.5);
	if (FilterMode == 4) return BCWeights(t, 1.0, 0.0);
	if (FilterMode == 5) return BCWeights(t, 1.0 / 3.0, 1.0 / 3.0);
	if (FilterMode == 6) return GaussianWeights(t);
	return LanczosWeights(t);
}

// --- Samplers ----------------------------------------------------------------

// Kernels with only positive weights (B-Spline, Gaussian):
// 4 bilinear taps give the exact 4x4 result.
float3 Sample4Tap(float2 uv)
{
	float2 pix = uv * SRC_SIZE - 0.5;
	float2 ip  = floor(pix);
	float2 t   = pix - ip;

	float4 wx = KernelWeights(t.x);
	float4 wy = KernelWeights(t.y);

	// Merge texel pairs (0,1) and (2,3) on each axis
	float2 g0 = float2(wx.x + wx.y, wy.x + wy.y);
	float2 g1 = float2(wx.z + wx.w, wy.z + wy.w);
	float2 p0 = ip - 1.0 + float2(wx.y, wy.y) / g0;
	float2 p1 = ip + 1.0 + float2(wx.w, wy.w) / g1;

	return Tap(float2(p0.x, p0.y)) * (g0.x * g0.y)
	     + Tap(float2(p1.x, p0.y)) * (g1.x * g0.y)
	     + Tap(float2(p0.x, p1.y)) * (g0.x * g1.y)
	     + Tap(float2(p1.x, p1.y)) * (g1.x * g1.y);
}

// Kernels with negative lobes (Catmull-Rom, Mitchell, Lanczos2):
// the two inner (positive) texels are merged into one bilinear tap,
// the outer (negative) texels are read individually.
// 5 taps = cross shape (corners dropped, weights renormalized),
// 9 taps = exact.
float3 SampleNegLobe(float2 uv)
{
	float2 pix = uv * SRC_SIZE - 0.5;
	float2 ip  = floor(pix);
	float2 t   = pix - ip;

	float4 wx = KernelWeights(t.x);
	float4 wy = KernelWeights(t.y);

	float2 wc = float2(wx.y + wx.z, wy.y + wy.z);          // inner pair weight
	float2 pc = ip + float2(wx.z, wy.z) / wc;              // inner pair position
	float2 p0 = ip - 1.0;                                  // outer texel (before)
	float2 p3 = ip + 2.0;                                  // outer texel (after)

	float3 col = Tap(pc) * (wc.x * wc.y)
	           + Tap(float2(p0.x, pc.y)) * (wx.x * wc.y)
	           + Tap(float2(p3.x, pc.y)) * (wx.w * wc.y)
	           + Tap(float2(pc.x, p0.y)) * (wc.x * wy.x)
	           + Tap(float2(pc.x, p3.y)) * (wc.x * wy.w);

	float wsum = wc.x * wc.y + (wx.x + wx.w) * wc.y + wc.x * (wy.x + wy.w);

#if ASPECT_RATIO_CUBIC_TAPS >= 9
	col += Tap(float2(p0.x, p0.y)) * (wx.x * wy.x)
	     + Tap(float2(p3.x, p0.y)) * (wx.w * wy.x)
	     + Tap(float2(p0.x, p3.y)) * (wx.x * wy.w)
	     + Tap(float2(p3.x, p3.y)) * (wx.w * wy.w);
	wsum += (wx.x + wx.w) * (wy.x + wy.w);
#endif

	return col / wsum;
}

// Sharp bilinear: keeps texel centers crisp, blends only near texel borders
float3 SampleSharpBilinear(float2 uv)
{
	float2 texel      = uv * SRC_SIZE;
	float2 region     = (0.5 - 0.5 / SharpBilinear).xx;
	float2 centerDist = frac(texel) - 0.5;
	float2 f          = (centerDist - clamp(centerDist, -region, region)) * SharpBilinear + 0.5;

	return tex2Dlod(BackBufferLinear, float4((floor(texel) + f) * SRC_RCP, 0.0, 0.0)).rgb;
}

// Main filter selector
float3 SampleBackBuffer(float2 uv)
{
	[branch] if (FilterMode == 0)
		return tex2Dlod(BackBufferNearest, float4(uv, 0.0, 0.0)).rgb;
	else if (FilterMode == 1)
		return tex2Dlod(BackBufferLinear, float4(uv, 0.0, 0.0)).rgb;
	else if (FilterMode == 2)
		return SampleSharpBilinear(uv);
	else if (FilterMode == 4 || FilterMode == 6)
		return Sample4Tap(uv);  // B-Spline, Gaussian (positive weights only)
	else
		return SampleNegLobe(uv); // Catmull-Rom, Mitchell, Lanczos2 (modes 3, 5, 7)
}

#if ASPECT_RATIO_USE_LAYER
// Layer.fx logic: the layer is scaled and moved in screen space
static const float2 LAYER_RATIO = BUFFER_SCREEN_SIZE / float2(LAYER_SIZE_X, LAYER_SIZE_Y);

float4 SampleLayer(float2 texCoord)
{
    float2 pixelSize = ((Layer_Fit == 1) ? float2(1.0, 1.0) : LAYER_RATIO) / (Layer_Scale * 0.01);

    // Aspect ratio correction
    float deformation = abs(Layer_Aspect) + 1.0;

    if (Layer_Aspect < 0.0)
    {
        pixelSize.x /= deformation;
    }
    else if (Layer_Aspect > 0.0)
    {
        pixelSize.y /= deformation;
    }

    float2 layerUV = texCoord * pixelSize + Layer_Pos * (1.0 - pixelSize);

    return tex2Dlod(Layer_Sampler, float4(layerUV, 0.0, 0.0));
}
#endif

// Smooth mask of the picture rectangle for a centered coordinate (picture edge at +-0.5)
float PictureMask(float2 p)
{
	float2 edgeDist = 0.5 - abs(p);

	float maskX = saturate(edgeDist.x * BUFFER_WIDTH + 0.5);
	float maskY = saturate(edgeDist.y * BUFFER_HEIGHT + 0.5);

	return min(maskX, maskY);
}

#if ASPECT_RATIO_USE_FISHEYE
// Horizontal fisheye (from Fisheye Horizontal.fx): the strength depends on the
// distance from the vertical center, and scales the picture around its center.
// c = centered picture coordinate (picture edge at +-0.5).
// Returns the centered source coordinate. 'valid' is 0 where the lens folds back
// on itself (very strong negative distortion), so no ghost picture appears there.
float2 FisheyeWarp(float2 c, out float valid)
{
    float ay = abs(c.y);
    float f  = 1.0 + ay * ay * (fFisheyeDistortion + fFisheyeDistortionCubic * ay);

    valid = 1.0;

    [branch] if (UseLensValid)
    {
        float g = 1.0 + 3.0 * fFisheyeDistortion * ay * ay
                    + 4.0 * fFisheyeDistortionCubic * ay * ay * ay;

        valid = (g > 0.0) ? 1.0 : 0.0;
    }

    return c * f;
}
#endif

/*--------------.
| :: Shaders :: |
'--------------*/

float3 AspectRatioPS(
	float4 pixelPos : SV_Position,
	float2 texCoord : TEXCOORD
) : SV_Target
{
	// Center coordinates
	float2 aspectCoord = texCoord - 0.5;
	
	// Image position adjustment
	aspectCoord += float2(ia_XPOS, ia_YPOS);

	// Vertical resolution correction
	// aspectCoord.x *= 384.0 / 299.0; or aspectCoord.y *= 224.0 / 288.0;
	if (FIX_VRC)
	{
		aspectCoord.y *= 224.0 / 288.0;
	}

	// Aspect ratio correction
	float deformation = abs(A) + 1.0;

	if (A < 0.0)
	{
		aspectCoord.x *= deformation;
	}
	else if (A > 0.0)
	{
		aspectCoord.y *= deformation;
	}

	// Independent uniform zoom and reduction
	float scaling = (1.0 + Zoom * 0.01) / (1.0 + ReduceImage * 0.01);

	aspectCoord /= scaling;

	// Fisheye lens: warps the picture coordinates, so the picture borders follow the curve
	float  lensValid = 1.0;
	float2 warped    = aspectCoord;
	bool   useChroma = false;

#if ASPECT_RATIO_USE_FISHEYE
	warped    = FisheyeWarp(aspectCoord, lensValid);
	useChroma = (fFisheyeColorshift != 0.0);
#endif

	// Coordinates per color channel (the same for all three without Colorshift)
	float2 wR = warped;
	float2 wG = warped;
	float2 wB = warped;

#if ASPECT_RATIO_USE_FISHEYE
	[branch] if (fFisheyeColorshift != 0.0)
	{
		wR = warped * (1.0 + fFisheyeColorshift * 0.9);
		wG = warped * (1.0 + fFisheyeColorshift * 0.6);
		wB = warped * (1.0 + fFisheyeColorshift * 0.3);
	}
#endif

// Image borders and optional smooth mask
float3 maskRGB = lensValid.xxx;
float Mask     = lensValid;
float MaskMax  = lensValid;

[branch] if (UsePictureMask)
{
    if (useChroma)
        maskRGB = float3(PictureMask(wR), PictureMask(wG), PictureMask(wB));
    else
        maskRGB = PictureMask(wG).xxx;

    maskRGB *= lensValid;

    Mask    = min(min(maskRGB.r, maskRGB.g), maskRGB.b);
    MaskMax = max(max(maskRGB.r, maskRGB.g), maskRGB.b);
}

	// Background (border) color
	float3 bg = Color;

#if ASPECT_RATIO_USE_LAYER
	// Layer: sampled only where it can be visible
	// (below the image it only shows where the picture does not fully cover)
	float3 layerRGB = 0.0;
	float  layerA   = 0.0;

	[branch] if (Layer_Blend > 0.0 && (Layer_Order == 0 || Mask < 1.0))
	{
		float4 layer = SampleLayer(texCoord);
		float blend = Layer_Blend / 255.0;
		layerRGB = layer.rgb;
		layerA = layer.a * blend;
	}

	if (Layer_Order == 1) // below the image
		bg = lerp(bg, layerRGB, layerA);
#endif

	// Pixels fully outside the picture need no filtering at all
	float3 result = bg;

	[branch] if (MaskMax > 0.0)
	{
		float3 img;

		[branch] if (useChroma)
		{
			// One filtered read per color channel, each with its own lens coordinates
			img = float3(SampleBackBuffer(wR + 0.5).r,
			             SampleBackBuffer(wG + 0.5).g,
			             SampleBackBuffer(wB + 0.5).b);
		}
		else
			img = SampleBackBuffer(wG + 0.5);

		result = lerp(bg, img, maskRGB);
	}

#if ASPECT_RATIO_USE_LAYER
	if (Layer_Order == 0) // above the image
		result = lerp(result, layerRGB, layerA);
#endif

	return result;
}

/*-------------.
| :: Output :: |
'-------------*/

technique AspectRatioPS_Layer
<
	ui_label = "Aspect Ratio + Layer";
	ui_tooltip =
		"Image adjustment and aspect ratio.\n"
		"\n"
		"2019-2026\n"
		"Licensed under CC BY 4.0";
>
{
	pass
	{
		VertexShader = PostProcessVS;
		PixelShader = AspectRatioPS;
	}
}
