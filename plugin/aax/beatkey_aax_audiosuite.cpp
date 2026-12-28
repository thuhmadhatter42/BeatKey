#include "AAX.h"
#include "AAX_CHostProcessor.h"
#include "AAX_Errors.h"
#include "AAX_ICollection.h"
#include "AAX_IController.h"
#include "AAX_IEffectDescriptor.h"
#include "AAX_IEffectParameters.h"
#include "AAX_IPropertyMap.h"
#include "AAX_IString.h"
#include "beatkey_aax.h"
#include "../shared/bkp_view.h"
#include <cmath>
#include <cstring>
#include <new>

namespace {

constexpr const char* kRun = "AudioSuite Analyze";

class BeatKeyAaxHostProcessor final : public AAX_CHostProcessor {
public:
	static AAX_CHostProcessor* AAX_CALLBACK Create()
	{
		AAX_CHostProcessor* h = new (std::nothrow) BeatKeyAaxHostProcessor();
		if (!h) {
			bk_log("plugin", "AAX AudioSuite: out of memory for the host processor; Analyze will not run");
		}
		return h;
	}

	AAX_Result PreAnalyze(int32_t inAudioInCount, int32_t iWindowSize) override
	{
		begin(inAudioInCount, iWindowSize);
		return AAX_SUCCESS;
	}

	AAX_Result AnalyzeAudio(const float* const inAudioIns[], int32_t inAudioInCount, int32_t* ioWindowSize) override
	{
		feed(inAudioIns, inAudioInCount, ioWindowSize);
		return AAX_SUCCESS;
	}

	AAX_Result PostAnalyze() override
	{
		end();
		return AAX_SUCCESS;
	}

	AAX_Result PreRender(int32_t inAudioInCount, int32_t iAudioOutCount, int32_t iWindowSize) override
	{
		mRenderFrames = 0;
		mRenderIn = inAudioInCount;
		mRenderOut = iAudioOutCount;
		(void)iWindowSize;
		return AAX_SUCCESS;
	}

	AAX_Result RenderAudio(const float* const inAudioIns[], int32_t inAudioInCount, float* const inAudioOuts[], int32_t inAudioOutCount,
		int32_t* ioWindowSize) override
	{
		if (!ioWindowSize || *ioWindowSize <= 0 || !inAudioOuts) {
			return AAX_SUCCESS;
		}
		const size_t bytes = static_cast<size_t>(*ioWindowSize) * sizeof(float);
		for (int32_t c = 0; c < inAudioOutCount; c++) {
			if (!inAudioOuts[c]) {
				continue;
			}
			if (inAudioIns && c < inAudioInCount && inAudioIns[c]) {
				if (inAudioOuts[c] != inAudioIns[c]) {
					std::memmove(inAudioOuts[c], inAudioIns[c], bytes);
				}
			} else {
				std::memset(inAudioOuts[c], 0, bytes);
			}
		}
		mRenderFrames += *ioWindowSize;
		return AAX_SUCCESS;
	}

	AAX_Result PostRender() override
	{
		bkp_instance* const inst = mInst ? mInst : instance();
		bkp_log(inst, "AudioSuite Render: %d in / %d out, %lld frames passed through unchanged (Beat Key changes no audio)",
			static_cast<int>(mRenderIn), static_cast<int>(mRenderOut), static_cast<long long>(mRenderFrames));
		char suffix[64];
		if (bkp_clip_name_suffix(inst, suffix, sizeof suffix) == 0) {
			static const char* const kTold[] = { "the app renames the new file to the clip's name",
				"the Beat Key app is not open, so the file keeps Pro Tools' name", "sandboxed host, so the file keeps Pro Tools' name" };
			const int told = bkp_face_rendered(suffix);
			bkp_log(inst, "AudioSuite Render: clip name ends \"%s\": %s", suffix,
				told >= 0 && told <= 2 ? kTold[told] : "the app was not told");
		} else {
			bkp_log(inst, "AudioSuite Render: no clip name ending (no Analyze since the last render, or no key on show)");
		}
		bkp_clip_rendered(inst);
		return AAX_SUCCESS;
	}

	AAX_Result GetClipNameSuffix(int32_t inMaxLength, AAX_IString* outString) const override
	{
		char suffix[64] = {0};
		const bool named = mInst && bkp_clip_name_suffix(mInst, suffix, sizeof suffix) == 0;
		const bool fits = static_cast<int64_t>(std::strlen(suffix)) <= inMaxLength;
		bkp_log(mInst, "AudioSuite: Pro Tools asked for the clip name's ending (up to %d characters): \"%s\"%s", static_cast<int>(inMaxLength),
			suffix, !named || !fits ? ", so Pro Tools' own ending is used" : "");
		if (!outString || !named || !fits) {
			return AAX_ERROR_UNIMPLEMENTED;
		}
		*outString = suffix;
		return AAX_SUCCESS;
	}

private:
	void begin(int32_t channels, int32_t window)
	{
		mOpen = false;
		mInst = instance();
		if (!mInst) {
			return;
		}
		double rate = 0;
		AAX_CSampleRate sr = 0;
		const AAX_Result r = Controller() ? Controller()->GetSampleRate(&sr) : AAX_ERROR_NULL_OBJECT;
		if (r == AAX_SUCCESS) {
			rate = static_cast<double>(sr);
		}
		const int64_t range = GetInputRange();
		char err[256] = {0};
		if (bkp_clip_begin(mInst, rate, range > 0 ? static_cast<uint64_t>(range) : 0, err, sizeof err) != 0) {
			bkp_log(mInst, "%s REFUSED before it began: %s (AAX rate error %d, %d ch, window %d)", kRun, err, static_cast<int>(r),
				static_cast<int>(channels), static_cast<int>(window));
			return;
		}
		mOpen = true;
	}

	void feed(const float* const ins[], int32_t channels, const int32_t* window)
	{
		if (!mOpen || !mInst || !window || *window <= 0) {
			return;
		}
		if (bkp_clip_add(mInst, ins, static_cast<int>(channels), static_cast<uint32_t>(*window)) < 0) {
			finish();
			return;
		}
		uint64_t have = 0, want = 0;
		bkp_clip_progress(mInst, &have, &want);
		if (want > 0 && have >= want) {
			finish();
		}
	}

	void end()
	{
		if (!mOpen) {
			return;
		}
		uint64_t have = 0, want = 0;
		bkp_clip_progress(mInst, &have, &want);
		if (want > 0 && have < want) {
			bkp_clip_cancel(mInst, "Pro Tools ended the pass before the selection was in (cancelled?)");
			mOpen = false;
			return;
		}
		finish();
	}

	void finish()
	{
		mOpen = false;
		bk_reading r;
		char err[256] = {0};
		bkp_clip_end(mInst, kRun, &r, err, sizeof err);
	}

	bkp_instance* instance()
	{
		bkp_instance* inst = nullptr;
		uint32_t wrote = 0;
		AAX_IEffectParameters* const params = GetEffectParameters();
		const AAX_Result r = params ? params->GetCustomData(kBeatKeyAaxInstanceBlock, sizeof inst, &inst, &wrote) : AAX_ERROR_NULL_OBJECT;
		if (r != AAX_SUCCESS || wrote != sizeof inst || !inst) {
			bk_log("plugin", "%s: no instance from the data model (AAX error %d, %u bytes); nothing is read", kRun, static_cast<int>(r),
				static_cast<unsigned>(wrote));
			return nullptr;
		}
		return inst;
	}

	bkp_instance* mInst = nullptr;
	bool mOpen = false;
	int64_t mRenderFrames = 0;
	int32_t mRenderIn = 0, mRenderOut = 0;
};

struct Steps {
	AAX_Result first = AAX_SUCCESS;
	void check(AAX_Result r, const char* what)
	{
		if (r != AAX_SUCCESS) {
			bk_log("plugin", "AAX describe (AudioSuite): %s failed (AAX error %d)", what, static_cast<int>(r));
			if (first == AAX_SUCCESS) {
				first = r;
			}
		}
	}
};

}

AAX_Result BeatKeyAax_DescribeAudioSuite(AAX_ICollection* collection)
{
	Steps st;
	if (!collection) {
		st.check(AAX_ERROR_NULL_ARGUMENT, "no collection");
		return st.first;
	}
	AAX_IEffectDescriptor* const d = collection->NewDescriptor();
	if (!d) {
		st.check(AAX_ERROR_NULL_OBJECT, "NewDescriptor");
		return st.first;
	}
	AAX_IPropertyMap* const pm = d->NewPropertyMap();
	if (!pm) {
		st.check(AAX_ERROR_NULL_OBJECT, "NewPropertyMap");
		return st.first;
	}
	st.check(pm->AddProperty(AAX_eProperty_ManufacturerID, kBeatKeyAaxManufacturerID), "ManufacturerID");
	st.check(pm->AddProperty(AAX_eProperty_ProductID, kBeatKeyAaxASProductID), "ProductID");
	st.check(pm->AddProperty(AAX_eProperty_PlugInID_AudioSuite, kBeatKeyAaxASPlugInID), "PlugInID_AudioSuite");
	st.check(pm->AddProperty(AAX_eProperty_NumberOfInputs, AAX_eMaxAudioSuiteTracks), "NumberOfInputs");
	st.check(pm->AddProperty(AAX_eProperty_NumberOfOutputs, AAX_eMaxAudioSuiteTracks), "NumberOfOutputs");
	st.check(pm->AddProperty(AAX_eProperty_OptionalAnalysis, 1), "OptionalAnalysis");
	st.check(pm->AddProperty(AAX_eProperty_RequiresChunkCallsOnMainThread, 1), "RequiresChunkCallsOnMainThread");
	st.check(d->AddName("Beat Key"), "AddName");
	st.check(d->AddName("BeatKey"), "AddName");
	st.check(d->AddName("BtKy"), "AddName");
	st.check(d->AddCategory(AAX_ePlugInCategory_Effect), "AddCategory");
	st.check(d->AddProcPtr(reinterpret_cast<void*>(&BeatKeyAaxParameters::CreateAudioSuite), kAAX_ProcPtrID_Create_EffectParameters),
		"Create_EffectParameters");
	st.check(d->AddProcPtr(reinterpret_cast<void*>(&BeatKeyAaxHostProcessor::Create), kAAX_ProcPtrID_Create_HostProcessor),
		"Create_HostProcessor");
	st.check(d->AddProcPtr(reinterpret_cast<void*>(&BeatKeyAaxGUI_Create), kAAX_ProcPtrID_Create_EffectGUI), "Create_EffectGUI");
	st.check(d->SetProperties(pm), "SetProperties");
	st.check(collection->AddEffect(BEATKEY_AAX_AS_EFFECT_ID, d), "AddEffect");
	return st.first;
}
