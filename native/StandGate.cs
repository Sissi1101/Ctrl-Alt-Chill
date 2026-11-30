using System;

namespace CtrlAltChill
{
    public enum StandState
    {
        Starting, FrameBody, SitStill, StandUp, HoldStanding, Confirmed, Unavailable, Blocked, TimedOut, Rising, Seated
    }

    // MoveNet emits (y, x, confidence) for each of its 17 COCO landmarks.
    internal sealed class StandGate
    {
        private const int MaxSampleGapMs = 700;
        private readonly Hold seatedHold = new Hold(550, 3);
        private readonly Hold standingHold = new Hold(950, 4);
        private readonly Hold returnHold = new Hold(750, 4);
        private readonly bool trackSitting;
        private Pose seated;
        private Pose candidate;
        private StandState? resting;

        public StandGate(bool trackSitting = false)
        {
            this.trackSitting = trackSitting;
        }

        public StandState Observe(float[] landmarks, long timeMs)
        {
            var left = Pose.Read(landmarks, 0);
            var right = Pose.Read(landmarks, 1);
            if (resting == StandState.Confirmed)
                return ObserveReturnToSeat(BetterSeat(left, right), timeMs);

            var result = ObserveRise(left, right, timeMs);
            if (trackSitting && result == StandState.Confirmed)
            {
                resting = StandState.Confirmed;
                returnHold.Reset();
            }
            return resting ?? result;
        }

        private StandState ObserveRise(Pose left, Pose right, long timeMs)
        {

            if (seated == null)
            {
                var pose = BetterSeat(left, right);
                if (pose == null)
                {
                    candidate = null;
                    seatedHold.Reset();
                    return left == null && right == null ? StandState.FrameBody : StandState.SitStill;
                }
                if (candidate == null || candidate.Side != pose.Side ||
                    Distance(candidate.Hip, pose.Hip) > candidate.Torso * 0.22)
                {
                    candidate = pose;
                    seatedHold.Reset();
                }
                if (!seatedHold.Add(timeMs)) return StandState.SitStill;
                seated = pose;
                return StandState.StandUp;
            }

            var current = seated.Side == 0 ? left : right;
            if (current == null)
            {
                standingHold.Reset();
                return StandState.FrameBody;
            }
            if (!current.IsStanding || !HasRisen(current))
            {
                standingHold.Reset();
                return StandState.StandUp;
            }
            return standingHold.Add(timeMs) ? StandState.Confirmed : StandState.HoldStanding;
        }

        private StandState ObserveReturnToSeat(Pose current, long timeMs)
        {
            if (current == null || Distance(current.Hip, seated.Hip) > seated.Torso * 0.60 ||
                current.Torso < seated.Torso * 0.72 || current.Torso > seated.Torso * 1.35)
                returnHold.Reset();
            else if (returnHold.Add(timeMs))
            {
                seated = current;
                standingHold.Reset();
                resting = StandState.Seated;
            }
            return resting.Value;
        }

        private bool HasRisen(Pose current)
        {
            double scale = current.Torso / seated.Torso;
            return scale >= 0.72 && scale <= 1.35 &&
                seated.Hip.Y - current.Hip.Y >= 0.35 * seated.Torso &&
                Distance(seated.Ankle, current.Ankle) <= Math.Max(0.025, 0.42 * seated.Torso);
        }

        private static Pose BetterSeat(Pose left, Pose right)
        {
            if (left != null && !left.IsSeated) left = null;
            if (right != null && !right.IsSeated) right = null;
            if (left == null) return right;
            return right == null || left.Confidence >= right.Confidence ? left : right;
        }

        private static double Distance(Point a, Point b)
        {
            double x = a.X - b.X, y = a.Y - b.Y;
            return Math.Sqrt(x * x + y * y);
        }

        private static double Angle(Point a, Point joint, Point b)
        {
            double dot = (a.X - joint.X) * (b.X - joint.X) + (a.Y - joint.Y) * (b.Y - joint.Y);
            double length = Distance(a, joint) * Distance(b, joint);
            if (length < 0.000001) return 0;
            return Math.Acos(Math.Max(-1, Math.Min(1, dot / length))) * (180 / Math.PI);
        }

        internal struct Point
        {
            public float X, Y, Confidence;

            public Point(float[] landmarks, int index)
            {
                Y = landmarks[index * 3];
                X = landmarks[index * 3 + 1];
                Confidence = landmarks[index * 3 + 2];
            }

            public bool Visible
            {
                get { return Confidence >= 0.35f && X > 0.01f && X < 0.99f && Y > 0.01f && Y < 0.99f; }
            }
        }

        private sealed class Pose
        {
            public int Side;
            public Point Shoulder, Hip, Knee, Ankle;
            public double Torso, Confidence;

            public static Pose Read(float[] landmarks, int side)
            {
                if (landmarks == null || landmarks.Length != 51) return null;
                var pose = new Pose
                {
                    Side = side,
                    Shoulder = new Point(landmarks, 5 + side),
                    Hip = new Point(landmarks, 11 + side),
                    Knee = new Point(landmarks, 13 + side),
                    Ankle = new Point(landmarks, 15 + side)
                };
                if (!pose.Shoulder.Visible || !pose.Hip.Visible || !pose.Knee.Visible || !pose.Ankle.Visible) return null;
                pose.Torso = Distance(pose.Shoulder, pose.Hip);
                pose.Confidence = Math.Min(Math.Min(pose.Shoulder.Confidence, pose.Hip.Confidence),
                    Math.Min(pose.Knee.Confidence, pose.Ankle.Confidence));
                if (pose.Torso < 0.065 || pose.Hip.Y - pose.Shoulder.Y < pose.Torso * 0.54 ||
                    Distance(pose.Hip, pose.Knee) < 0.035 || Distance(pose.Knee, pose.Ankle) < 0.035)
                    return null;
                return pose;
            }

            public bool IsSeated
            {
                get
                {
                    double hip = Angle(Shoulder, Hip, Knee);
                    double knee = Angle(Hip, Knee, Ankle);
                    return hip >= 50 && hip <= 130 && knee >= 45 && knee <= 140 &&
                        Math.Abs(Knee.Y - Hip.Y) <= 0.63 * Torso &&
                        Ankle.Y - Knee.Y >= 0.25 * Torso;
                }
            }

            public bool IsStanding
            {
                get
                {
                    return Angle(Shoulder, Hip, Knee) >= 150 && Angle(Hip, Knee, Ankle) >= 155 &&
                        Knee.Y - Hip.Y >= 0.38 * Torso && Ankle.Y - Knee.Y >= 0.38 * Torso &&
                        Ankle.Y - Hip.Y >= 1.18 * Torso;
                }
            }
        }

        internal sealed class Hold
        {
            private readonly int timeRequired, samplesRequired;
            private int samples;
            private long start, previous;

            public Hold(int timeRequired, int samplesRequired)
            {
                this.timeRequired = timeRequired;
                this.samplesRequired = samplesRequired;
            }

            public void Reset() { samples = 0; }

            public bool Add(long timeMs)
            {
                if (samples == 0 || timeMs < previous || timeMs - previous > MaxSampleGapMs)
                {
                    start = timeMs;
                    samples = 0;
                }
                previous = timeMs;
                return ++samples >= samplesRequired && timeMs - start >= timeRequired;
            }
        }
    }
}
