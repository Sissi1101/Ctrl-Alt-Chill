using System;

namespace CtrlAltChill
{
    internal sealed class DeskStandGate
    {
        private const int RiseWindowMs = 500;
        private readonly StandGate.Hold seatedHold = new StandGate.Hold(550, 4);
        private readonly StandGate.Hold returnHold = new StandGate.Hold(750, 4);
        private readonly bool trackSitting;
        private Pose seated, seatedCandidate;
        private long lastTrackedAt, previousRiseAt;
        private double previousRise;
        private StandState? resting;

        public DeskStandGate(bool trackSitting = false)
        {
            this.trackSitting = trackSitting;
        }

        public StandState Observe(float[] landmarks, long timeMs)
        {
            var current = Pose.Read(landmarks);
            if (resting == StandState.Confirmed)
                return ObserveReturnToSeat(current, timeMs);

            var result = ObserveRise(current, timeMs);
            if (trackSitting && result == StandState.Confirmed)
            {
                resting = StandState.Confirmed;
                returnHold.Reset();
            }
            return resting ?? result;
        }

        private StandState ObserveRise(Pose current, long timeMs)
        {
            // After a confirmed sit, keep the reference even if the user briefly leaves the frame.
            if (!resting.HasValue && timeMs - lastTrackedAt > 1600)
            {
                seated = null;
                previousRise = 0;
            }
            if (seated == null)
                return RecordSeatedPose(current, timeMs);

            double threshold = Math.Max(0.065, Math.Min(0.15, seated.Width * 0.40));
            double earlyRise = threshold * 0.56;
            bool continued = previousRise > 0 && timeMs - previousRiseAt <= RiseWindowMs;
            if (!current.HasShoulders)
            {
                if (!continued || !HeadMovedUp(current, earlyRise * 0.62))
                {
                    previousRise = 0;
                    return StandState.FrameBody;
                }
                return CanFinishOutsideFrame(current, threshold) ? StandState.Confirmed : StandState.Rising;
            }

            double scale = current.Width / seated.Width;
            double rise = Math.Min(seated.Left.Y - current.Left.Y, seated.Right.Y - current.Right.Y);
            double sidewaysLimit = continued && previousRise >= threshold ? 0.90 : 0.58;
            bool matchesShoulders = scale >= 0.70 && scale <= 1.34 &&
                Math.Abs(current.Center - seated.Center) <= seated.Width * sidewaysLimit &&
                Math.Abs(current.Right.Y - current.Left.Y) <= current.Width * 0.36;
            if (matchesShoulders) lastTrackedAt = timeMs;
            if (!matchesShoulders || rise < earlyRise || !HeadMovedUp(current, rise * 0.62))
            {
                previousRise = 0;
                return StandState.StandUp;
            }
            bool confirmed = continued && rise >= previousRise - threshold * 0.15 &&
                Math.Max(rise, previousRise) >= threshold;
            previousRise = rise;
            previousRiseAt = timeMs;
            return confirmed ? StandState.Confirmed : StandState.Rising;
        }

        private StandState ObserveReturnToSeat(Pose current, long timeMs)
        {
            if (!current.MatchesSeat(seated))
                returnHold.Reset();
            else if (returnHold.Add(timeMs))
            {
                seated = current;
                lastTrackedAt = timeMs;
                previousRise = 0;
                resting = StandState.Seated;
            }
            return resting.Value;
        }

        private StandState RecordSeatedPose(Pose current, long timeMs)
        {
            if (!current.IsSeatedReference)
            {
                seatedCandidate = null;
                seatedHold.Reset();
                return StandState.FrameBody;
            }
            if (seatedCandidate == null || !seatedCandidate.IsNear(current))
            {
                seatedCandidate = current;
                seatedHold.Reset();
            }
            if (!seatedHold.Add(timeMs)) return StandState.SitStill;
            seated = current;
            seatedCandidate = null;
            seatedHold.Reset();
            lastTrackedAt = timeMs;
            return StandState.StandUp;
        }

        private bool CanFinishOutsideFrame(Pose current, double threshold)
        {
            // Missing landmarks can finish a measured rise, but cannot start one.
            if (!HeadMovedUp(current, threshold * 0.62)) return false;
            if (!current.Left.Visible && !current.Right.Visible) return previousRise >= threshold;
            var remaining = current.Left.Visible ? current.Left : current.Right;
            var reference = current.Left.Visible ? seated.Left : seated.Right;
            return reference.Y - remaining.Y >= Math.Max(threshold, previousRise - threshold * 0.15) &&
                Math.Abs(remaining.X - reference.X) <= seated.Width * 0.58;
        }

        private bool HeadMovedUp(Pose current, double minimum)
        {
            return !current.Head.Visible || (seated.Head.Y - current.Head.Y >= minimum &&
                Math.Abs(current.Head.X - seated.Head.X) <= seated.Width * 0.64);
        }

        private sealed class Pose
        {
            public StandGate.Point Head, Left, Right;
            public double Width { get { return Math.Abs(Left.X - Right.X); } }
            public double Center { get { return (Left.X + Right.X) / 2.0; } }
            public bool HasShoulders { get { return Left.Visible && Right.Visible; } }
            public bool IsSeatedReference
            {
                get
                {
                    if (!Head.Visible || !HasShoulders || Width < 0.09) return false;
                    double gap = (Left.Y + Right.Y) / 2.0 - Head.Y;
                    return gap >= Width * 0.18 && gap <= Width * 1.05 &&
                        Math.Abs(Head.X - Center) <= Width * 0.38 &&
                        Math.Abs(Right.Y - Left.Y) <= Width * 0.35;
                }
            }

            public static Pose Read(float[] landmarks)
            {
                if (landmarks == null || landmarks.Length != 51) return new Pose();
                return new Pose
                {
                    Head = new StandGate.Point(landmarks, 0),
                    Left = new StandGate.Point(landmarks, 5),
                    Right = new StandGate.Point(landmarks, 6)
                };
            }

            public bool IsNear(Pose other)
            {
                double tolerance = Math.Max(0.014, Width * 0.12);
                return IsNear(Head, other.Head, tolerance) && IsNear(Left, other.Left, tolerance) &&
                    IsNear(Right, other.Right, tolerance);
            }

            public bool MatchesSeat(Pose reference)
            {
                if (!IsSeatedReference) return false;
                double scale = Width / reference.Width;
                double vertical = Math.Max(0.026, Math.Min(0.055, reference.Width * 0.20));
                return scale >= 0.72 && scale <= 1.32 &&
                    Math.Abs(Center - reference.Center) <= reference.Width * 0.48 &&
                    Math.Abs(Left.Y - reference.Left.Y) <= vertical &&
                    Math.Abs(Right.Y - reference.Right.Y) <= vertical &&
                    Math.Abs(Head.Y - reference.Head.Y) <= vertical * 1.25;
            }

            private static bool IsNear(StandGate.Point point, StandGate.Point other, double tolerance)
            {
                return Math.Abs(point.X - other.X) <= tolerance && Math.Abs(point.Y - other.Y) <= tolerance;
            }
        }
    }
}
